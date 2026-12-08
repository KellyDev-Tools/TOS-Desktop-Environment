//! Integration test: the real tos-brain binary survives a client
//! that vanishes mid-session and serves the next client the
//! preserved session state.
//!
//! The Brain is spawned as a subprocess on ephemeral ports with an
//! isolated temp config/state directory (the same TOS_CONFIG +
//! HOME/XDG isolation the face's real-Brain specs use), so the
//! developer's own Brain and state are never touched. Client A
//! connects over WSS (the Brain serves a self-signed certificate;
//! the test client accepts any certificate — the point here is
//! liveness and protocol, not PKI), reads the state and display
//! sync frames, then drops its socket WITHOUT a WebSocket Close
//! frame — the abrupt-disconnect case (crash, network yank).
//! Client B then connects to the same Brain and must receive the
//! same session state: the Brain kept the session, not the socket.

use std::fs;
use std::net::TcpListener as StdTcpListener;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

use futures_util::{SinkExt, StreamExt};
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
    // Kept alive for the guard's lifetime; removing the temp dir
    // while the Brain runs would pull its state out from under it.
    _dir: tempfile::TempDir,
}

impl BrainProcess {
    fn alive(&mut self) -> bool {
        matches!(self.child.try_wait(), Ok(None))
    }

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

fn spawn_brain() -> (BrainProcess, u16) {
    let dir = tempfile::tempdir().expect("temp dir");
    let ws_port = free_port();
    let anchor_port = free_port();
    let uds_path = dir.path().join("brain.sock");
    let config_path = dir.path().join("tos.toml");
    fs::write(
        &config_path,
        format!(
            "[remote]\nanchor_port = {anchor_port}\nws_port = {ws_port}\n\
             bind_address = \"127.0.0.1\"\nuds_path = \"{}\"\n\
             mdns_enabled = false\nremote_access = false\n",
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
    (BrainProcess { child, log_path, _dir: dir }, ws_port)
}

// --- WSS client --------------------------------------------------------

/// The Brain's certificate is self-signed by design; the test
/// accepts any certificate rather than modelling a PKI.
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

/// Connect, retrying while the Brain is still booting; fail loudly
/// (with the Brain's log) if it exits or never comes up.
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

// --- Face-protocol helpers ----------------------------------------------

/// Read frames until one starts with `prefix` (the Brain also
/// pushes `state_delta:` / `heartbeat` frames on the same socket;
/// those are skipped, exactly as a face skips what it doesn't
/// consume).
async fn next_frame_with(ws: &mut WsClient, prefix: &str) -> String {
    let read = async {
        while let Some(msg) = ws.next().await {
            match msg {
                Ok(Message::Text(text)) if text.starts_with(prefix) => return text,
                Ok(_) => continue,
                Err(e) => panic!("socket error while waiting for {prefix}: {e}"),
            }
        }
        panic!("socket closed while waiting for {prefix}");
    };
    timeout(Duration::from_secs(15), read)
        .await
        .unwrap_or_else(|_| panic!("timed out waiting for frame {prefix}"))
}

async fn get_state(ws: &mut WsClient, id: u32) -> serde_json::Value {
    ws.send(Message::Text(format!("cmd:{id}:get_state:")))
        .await
        .expect("send get_state");
    let frame = next_frame_with(ws, &format!("res:{id}:")).await;
    let payload = frame
        .strip_prefix(&format!("res:{id}:"))
        .expect("res prefix");
    serde_json::from_str(payload).expect("get_state payload is JSON state")
}

async fn display_subscribe(ws: &mut WsClient, id: u32) -> String {
    ws.send(Message::Text(format!("cmd:{id}:display_subscribe:")))
        .await
        .expect("send display_subscribe");
    next_frame_with(ws, &format!("res:{id}:")).await
}

fn sector_ids(state: &serde_json::Value) -> Vec<String> {
    state
        .get("sectors")
        .and_then(|s| s.as_array())
        .map(|sectors| {
            sectors
                .iter()
                .filter_map(|s| s.get("id").and_then(|id| id.as_str()).map(str::to_owned))
                .collect()
        })
        .unwrap_or_default()
}

// --- The test ------------------------------------------------------------

#[tokio::test]
async fn brain_survives_abrupt_disconnect_and_resyncs_next_client() {
    let (mut brain, ws_port) = spawn_brain();

    // Client A: connect, read the session state and the display
    // sync frame a face lives on.
    let mut client_a = connect_when_ready(&mut brain, ws_port).await;
    let state_a = get_state(&mut client_a, 1).await;
    let sectors_a = sector_ids(&state_a);
    assert!(
        !sectors_a.is_empty(),
        "client A must see at least one session sector, got: {state_a}"
    );
    let sync_a = display_subscribe(&mut client_a, 2).await;
    assert!(
        sync_a.contains("display_snapshot:"),
        "client A must receive a display snapshot, got: {sync_a:.120}"
    );

    // Abrupt drop: the socket is destroyed without a Close frame.
    drop(client_a);
    sleep(Duration::from_millis(500)).await;
    assert!(
        brain.alive(),
        "tos-brain must survive an abrupt client disconnect. Log tail:\n{}",
        brain.log_tail()
    );

    // Client B: the same Brain serves the preserved session state.
    let mut client_b = connect_when_ready(&mut brain, ws_port).await;
    let state_b = get_state(&mut client_b, 1).await;
    assert_eq!(
        sector_ids(&state_b),
        sectors_a,
        "client B must see the same session sectors client A left behind"
    );
    let sync_b = display_subscribe(&mut client_b, 2).await;
    assert!(
        sync_b.contains("display_snapshot:"),
        "client B must receive a display snapshot, got: {sync_b:.120}"
    );
    assert!(
        brain.alive(),
        "tos-brain must still be alive after resyncing client B. Log tail:\n{}",
        brain.log_tail()
    );
}
