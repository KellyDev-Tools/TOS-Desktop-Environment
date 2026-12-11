//! Integration test: Brain connection token auth.
//!
//! The real tos-brain binary is spawned on ephemeral ports with an
//! isolated temp config/state directory (the same TOS_CONFIG +
//! HOME/XDG isolation the reconnect suite uses). With a token
//! configured, a remote (WebSocket) caller that has not presented
//! `auth:<token>` gets loud refusals and no pushes; a wrong token
//! closes the connection; the right token opens the streams. The
//! local UDS path is unaffected either way, and a Brain with no
//! token configured keeps the pre-auth behaviour (including
//! accepting a presented token as a no-op).

use std::fs;
use std::net::TcpListener as StdTcpListener;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

use futures_util::{SinkExt, StreamExt};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::time::{sleep, timeout};
use tokio_rustls::TlsConnector;
use tokio_tungstenite::tungstenite::Message;

type WsClient =
    tokio_tungstenite::WebSocketStream<tokio_rustls::client::TlsStream<TcpStream>>;

// --- Brain subprocess -------------------------------------------------

struct BrainProcess {
    child: Child,
    log_path: PathBuf,
    uds_path: PathBuf,
    // Kept alive for the guard's lifetime.
    _dir: tempfile::TempDir,
}

impl BrainProcess {
    fn log_tail(&self) -> String {
        let text = fs::read_to_string(&self.log_path).unwrap_or_default();
        let tail: Vec<&str> = text.lines().rev().take(20).collect();
        tail.into_iter().rev().collect::<Vec<_>>().join("\n")
    }
}

impl Drop for BrainProcess {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn free_port() -> u16 {
    StdTcpListener::bind("127.0.0.1:0")
        .expect("bind ephemeral port")
        .local_addr()
        .expect("local addr")
        .port()
}

/// Spawn a Brain whose [remote] section carries `remote_extra`
/// (auth lines) on top of the isolated loopback baseline.
/// `files` are written into the temp dir before spawn (name,
/// contents), for the token-file case.
fn spawn_brain(remote_extra: &str) -> (BrainProcess, u16) {
    spawn_brain_with_files(remote_extra, &[])
}

fn spawn_brain_with_files(
    remote_extra: &str,
    files: &[(&str, &str)],
) -> (BrainProcess, u16) {
    let dir = tempfile::tempdir().expect("temp dir");
    for (name, contents) in files {
        fs::write(dir.path().join(name), contents).expect("write fixture file");
    }
    let ws_port = free_port();
    let anchor_port = free_port();
    let uds_path = dir.path().join("brain.sock");
    // The token-file case points auth_token_file into the temp
    // dir via this placeholder.
    let remote_extra = remote_extra.replace("{DIR}", &dir.path().display().to_string());
    let config_path = dir.path().join("tos.toml");
    fs::write(
        &config_path,
        format!(
            "[remote]\nanchor_port = {anchor_port}\nws_port = {ws_port}\n\
             bind_address = \"127.0.0.1\"\nuds_path = \"{}\"\n\
             mdns_enabled = false\nremote_access = false\n{remote_extra}\n",
            uds_path.display()
        ),
    )
    .expect("write test config");
    let home = dir.path().join("home");
    fs::create_dir_all(&home).expect("fixture home");
    let log_path = dir.path().join("brain.log");
    let log = fs::File::create(&log_path).expect("brain log file");
    let child = Command::new(env!("CARGO_BIN_EXE_tos-brain"))
        .env("TOS_CONFIG", &config_path)
        .env("HOME", &home)
        .env("XDG_CONFIG_HOME", dir.path().join("config"))
        .env("XDG_DATA_HOME", dir.path().join("data"))
        .env("RUST_LOG", "warn")
        .stdout(Stdio::null())
        .stderr(Stdio::from(log))
        .spawn()
        .expect("spawn tos-brain");
    (
        BrainProcess {
            child,
            log_path,
            uds_path,
            _dir: dir,
        },
        ws_port,
    )
}

// --- WSS client --------------------------------------------------------

#[derive(Debug)]
struct AcceptAnyCert;

impl rustls::client::danger::ServerCertVerifier for AcceptAnyCert {
    fn verify_server_cert(
        &self,
        _end_entity: &rustls::pki_types::CertificateDer<'_>,
        _intermediates: &[rustls::pki_types::CertificateDer<'_>],
        _server_name: &rustls::pki_types::ServerName<'_>,
        _ocsp_response: &[u8],
        _now: rustls::pki_types::UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        Ok(rustls::client::danger::ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &rustls::pki_types::CertificateDer<'_>,
        _dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }

    fn verify_tls13_signature(
        &self,
        _message: &[u8],
        _cert: &rustls::pki_types::CertificateDer<'_>,
        _dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        vec![
            rustls::SignatureScheme::RSA_PKCS1_SHA256,
            rustls::SignatureScheme::ECDSA_NISTP256_SHA256,
            rustls::SignatureScheme::RSA_PKCS1_SHA384,
            rustls::SignatureScheme::ECDSA_NISTP384_SHA384,
            rustls::SignatureScheme::RSA_PKCS1_SHA512,
            rustls::SignatureScheme::ECDSA_NISTP521_SHA512,
            rustls::SignatureScheme::RSA_PSS_SHA256,
            rustls::SignatureScheme::RSA_PSS_SHA384,
            rustls::SignatureScheme::RSA_PSS_SHA512,
            rustls::SignatureScheme::ED25519,
            rustls::SignatureScheme::ED448,
        ]
    }
}

fn tls_connector() -> TlsConnector {
    static INIT: std::sync::Once = std::sync::Once::new();
    INIT.call_once(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
    let config = rustls::ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(AcceptAnyCert))
        .with_no_client_auth();
    TlsConnector::from(Arc::new(config))
}

async fn ws_connect(port: u16) -> std::io::Result<WsClient> {
    let tcp = TcpStream::connect(("127.0.0.1", port)).await?;
    let server_name = rustls::pki_types::ServerName::try_from("127.0.0.1")
        .expect("IP server name")
        .to_owned();
    let tls = tls_connector()
        .connect(server_name, tcp)
        .await
        .map_err(std::io::Error::other)?;
    tokio_tungstenite::client_async(format!("wss://127.0.0.1:{port}"), tls)
        .await
        .map(|(ws, _response)| ws)
        .map_err(std::io::Error::other)
}

async fn connect_when_ready(brain: &mut BrainProcess, port: u16) -> WsClient {
    let deadline = Instant::now() + Duration::from_secs(60);
    loop {
        if let Ok(Some(status)) = brain.child.try_wait() {
            panic!("tos-brain exited early ({status}). Log tail:\n{}", brain.log_tail());
        }
        match ws_connect(port).await {
            Ok(ws) => return ws,
            Err(e) => {
                if Instant::now() >= deadline {
                    panic!("tos-brain never accepted a WSS connection: {e}\nLog tail:\n{}", brain.log_tail());
                }
                sleep(Duration::from_millis(250)).await;
            }
        }
    }
}

/// Send one cmd:-wrapped command and return its res: payload,
/// skipping push frames.
async fn command(ws: &mut WsClient, id: u32, cmd: &str) -> String {
    ws.send(Message::Text(format!("cmd:{id}:{cmd}")))
        .await
        .expect("send command");
    let prefix = format!("res:{id}:");
    let read = async {
        while let Some(msg) = ws.next().await {
            match msg {
                Ok(Message::Text(text)) if text.starts_with(&prefix) => {
                    return text[prefix.len()..].to_string();
                }
                Ok(_) => continue,
                Err(e) => panic!("socket error waiting for {prefix}: {e}"),
            }
        }
        panic!("socket closed waiting for {prefix}");
    };
    timeout(Duration::from_secs(15), read)
        .await
        .unwrap_or_else(|_| panic!("timed out waiting for {prefix}"))
}

// --- The tests ----------------------------------------------------------

#[tokio::test]
async fn token_configured_refuses_until_auth_and_closes_on_wrong_token() {
    let (mut brain, port) = spawn_brain("auth_token = \"s3cret-test-token\"");

    // Unauthenticated: stream commands refused loudly, with the
    // caller's cmd id, and no state leaks.
    let mut ws = connect_when_ready(&mut brain, port).await;
    let res = command(&mut ws, 1, "get_state:").await;
    assert!(
        res.starts_with("ERROR: authentication required"),
        "unauthenticated get_state must be refused, got: {res}"
    );
    let res = command(&mut ws, 2, "terminal_text:{\"text\":\"ls\"}").await;
    assert!(
        res.starts_with("ERROR: authentication required"),
        "unauthenticated terminal_text must be refused, got: {res}"
    );

    // Wrong token: loud refusal, then the Brain closes.
    let res = command(&mut ws, 3, "auth:not-the-token").await;
    assert!(
        res.starts_with("ERROR: authentication failed"),
        "wrong token must be refused, got: {res}"
    );
    let closed = timeout(Duration::from_secs(5), async {
        while let Some(msg) = ws.next().await {
            match msg {
                Ok(Message::Close(_)) | Err(_) => return true,
                Ok(_) => continue,
            }
        }
        true
    })
    .await;
    assert!(closed.is_ok(), "Brain must close after a wrong token");

    // Right token: auth answers OK and the streams open.
    let mut ws = connect_when_ready(&mut brain, port).await;
    let res = command(&mut ws, 1, "auth:s3cret-test-token").await;
    assert_eq!(res, "OK");
    let res = command(&mut ws, 2, "get_state:").await;
    let state: serde_json::Value =
        serde_json::from_str(&res).expect("get_state payload is JSON state after auth");
    assert!(state.get("sectors").is_some(), "state has sectors: {res}");

    // UDS is local-trust: no auth, full surface, token or not.
    let mut uds = tokio::net::UnixStream::connect(&brain.uds_path)
        .await
        .expect("connect UDS");
    uds.write_all(b"get_state:\n").await.expect("write UDS");
    let mut lines = BufReader::new(uds).lines();
    let line = timeout(Duration::from_secs(10), lines.next_line())
        .await
        .expect("UDS reply in time")
        .expect("UDS read")
        .expect("UDS reply line");
    let state: serde_json::Value =
        serde_json::from_str(&line).expect("UDS get_state payload is JSON state");
    assert!(state.get("sectors").is_some());
}

#[tokio::test]
async fn token_from_file_authenticates() {
    // The co-located flow: the token lives in a file the Brain
    // reads at startup; the local face reads the same file.
    let (mut brain, port) = spawn_brain_with_files(
        "auth_token_file = \"{DIR}/auth-token\"",
        &[("auth-token", "file-token-123\n")],
    );
    let mut ws = connect_when_ready(&mut brain, port).await;
    let res = command(&mut ws, 1, "get_state:").await;
    assert!(
        res.starts_with("ERROR: authentication required"),
        "file-configured token must gate the streams, got: {res}"
    );
    let res = command(&mut ws, 2, "auth:file-token-123").await;
    assert_eq!(res, "OK");
    let res = command(&mut ws, 3, "get_state:").await;
    assert!(serde_json::from_str::<serde_json::Value>(&res).is_ok());
}

#[tokio::test]
async fn no_token_configured_keeps_pre_auth_behaviour() {
    let (mut brain, port) = spawn_brain("");
    let mut ws = connect_when_ready(&mut brain, port).await;
    // Commands flow without auth…
    let res = command(&mut ws, 1, "get_state:").await;
    assert!(
        serde_json::from_str::<serde_json::Value>(&res).is_ok(),
        "tokenless Brain serves get_state, got: {res}"
    );
    // …and presenting a token anyway is a harmless no-op, so a
    // face can always present whatever it holds.
    let res = command(&mut ws, 2, "auth:whatever-the-face-holds").await;
    assert_eq!(res, "OK");
    let res = command(&mut ws, 3, "get_state:").await;
    assert!(serde_json::from_str::<serde_json::Value>(&res).is_ok());
}
