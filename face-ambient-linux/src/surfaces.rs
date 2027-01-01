//! Surface specifications for the ambient face.
//!
//! Pure data and helpers — no GTK — so the slice's surface contract
//! (which layer, which anchors, who may take the keyboard) is unit
//! tested without a display. `main.rs` wires these specs to real
//! layer-shell windows.

use std::path::PathBuf;

/// The face's application ID — one process, one ID, all three
/// surfaces. Hosts that cannot see layer-shell namespaces (GNOME /
/// Mutter) tell the surfaces apart by this ID plus `window_title`.
pub const APP_ID: &str = "net.kellydev.tos.face.ambient";

/// The three surfaces of the Phase 1 slice.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Surface {
    /// The persistent terminal session, dimmed at rest, under everything.
    Background,
    /// The glanceable status strip. Never takes focus.
    Chips,
    /// CommandHub, summoned on demand, takes focus while in use.
    Prompt,
}

impl Surface {
    pub fn name(self) -> &'static str {
        match self {
            Self::Background => "background",
            Self::Chips => "chips",
            Self::Prompt => "prompt",
        }
    }

    /// layer-shell namespace, so compositors/users can target each
    /// surface with rules (blur, animations) independently.
    pub fn namespace(self) -> &'static str {
        match self {
            Self::Background => "tos-background",
            Self::Chips => "tos-chips",
            Self::Prompt => "tos-prompt",
        }
    }

    /// Host-visible window title. On layer-shell compositors the
    /// namespace carries identity and the title is never seen; on
    /// hosts without layer-shell (GNOME) the title is the only
    /// per-surface identity a window manager or Shell extension
    /// can match on, so it is part of the contract: stable,
    /// distinct per surface, equal to the namespace.
    pub fn window_title(self) -> &'static str {
        self.namespace()
    }

    pub fn all() -> [Surface; 3] {
        [Self::Background, Self::Chips, Self::Prompt]
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LayerKind {
    Background,
    Top,
    Overlay,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Keyboard {
    /// Never receives keyboard input.
    None,
    /// Grabs the keyboard while visible (the prompt, while summoned).
    Exclusive,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SurfaceSpec {
    pub surface: Surface,
    pub layer: LayerKind,
    pub anchor_top: bool,
    pub anchor_bottom: bool,
    pub anchor_left: bool,
    pub anchor_right: bool,
    /// -1 = cover the whole output (background); 0 = reserve nothing.
    pub exclusive_zone: i32,
    pub keyboard: Keyboard,
    /// Transparent window background; the web UI paints what it wants
    /// (the prompt's centered card, the chips strip) and the rest of
    /// the desktop shows through.
    pub transparent: bool,
    pub start_visible: bool,
    /// 0 = sized by anchors / content.
    pub default_width: i32,
    pub default_height: i32,
}

pub fn spec(surface: Surface) -> SurfaceSpec {
    match surface {
        Surface::Background => SurfaceSpec {
            surface,
            layer: LayerKind::Background,
            anchor_top: true,
            anchor_bottom: true,
            anchor_left: true,
            anchor_right: true,
            exclusive_zone: -1,
            keyboard: Keyboard::None,
            transparent: false,
            start_visible: true,
            default_width: 0,
            default_height: 0,
        },
        Surface::Chips => SurfaceSpec {
            surface,
            layer: LayerKind::Top,
            anchor_top: true,
            anchor_bottom: false,
            anchor_left: true,
            anchor_right: true,
            exclusive_zone: 0,
            keyboard: Keyboard::None,
            transparent: true,
            start_visible: true,
            default_width: 0,
            // Three 44px touch rows (entries, launches when any
            // exist, controls) plus gaps/padding.
            default_height: 156,
        },
        Surface::Prompt => SurfaceSpec {
            surface,
            layer: LayerKind::Overlay,
            // Full-output surface with a transparent background; the web
            // UI centers the prompt card and paints the dim/zoom backdrop.
            // Motion (zoom/slide) is a web-side transition, per the spec.
            anchor_top: true,
            anchor_bottom: true,
            anchor_left: true,
            anchor_right: true,
            exclusive_zone: 0,
            keyboard: Keyboard::Exclusive,
            transparent: true,
            start_visible: false,
            default_width: 0,
            default_height: 0,
        },
    }
}

/// The URL a surface's web view loads: the shared face build, routed by
/// the `surface` query parameter (see `+page.svelte`), optionally
/// appending a `brain=<url>` query parameter so the web UI connects
/// directly to a configured Brain WebSocket endpoint.
pub fn ui_url_with_brain(base: &str, surface: Surface, brain_url: Option<&str>) -> String {
    let sep = if base.contains('?') { '&' } else { '?' };
    let mut url = format!("{base}{sep}surface={}", surface.name());
    if let Some(brain) = brain_url.map(str::trim).filter(|s| !s.is_empty()) {
        url.push_str("&brain=");
        url.push_str(&encode_query_component(brain));
    }
    url
}

fn encode_query_component(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for b in input.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => {
                out.push_str(&format!("%{b:02X}"));
            }
        }
    }
    out
}

/// The local auth token file: `$XDG_CONFIG_HOME/tos/auth-token`,
/// falling back to `~/.config/tos/auth-token`. This is the same
/// file the Brain resolves its connection token from, so a
/// co-located face authenticates automatically — the user creates
/// the file once (mode 600; it is a credential) and never types
/// the token into the desktop face.
pub fn auth_token_path_from(
    xdg_config_home: Option<&str>,
    home: Option<&str>,
) -> Option<PathBuf> {
    if let Some(dir) = xdg_config_home.map(str::trim).filter(|s| !s.is_empty()) {
        return Some(PathBuf::from(dir).join("tos").join("auth-token"));
    }
    home.map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|h| PathBuf::from(h).join(".config").join("tos").join("auth-token"))
}

/// Token file path from the process environment.
pub fn auth_token_path() -> Option<PathBuf> {
    auth_token_path_from(
        std::env::var("XDG_CONFIG_HOME").ok().as_deref(),
        std::env::var("HOME").ok().as_deref(),
    )
}

/// Read the token file. Absent, unreadable, or empty means no
/// token — a supported configuration (tokenless Brain), never an
/// error worth crashing or alarming over.
pub fn read_auth_token(path: &std::path::Path) -> Option<String> {
    let contents = std::fs::read_to_string(path).ok()?;
    let token = contents.trim();
    if token.is_empty() {
        None
    } else {
        Some(token.to_string())
    }
}

/// The script the shell injects into each surface at document
/// start, handing the web UI the local token as
/// `window.__tosAuthToken`. The Svelte face prefers this over any
/// manually stored token. The value is escaped as a JS string
/// literal; `<` is unicode-escaped so the token can never break
/// out of the script context.
pub fn auth_token_injection_script(token: &str) -> String {
    let mut escaped = String::with_capacity(token.len());
    for c in token.chars() {
        match c {
            '"' => escaped.push_str("\\\""),
            '\\' => escaped.push_str("\\\\"),
            '<' => escaped.push_str("\\u003c"),
            c if (c as u32) < 0x20 => {
                escaped.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => escaped.push(c),
        }
    }
    format!("window.__tosAuthToken = \"{escaped}\";")
}

/// Where the face listens for prompt commands. One face per user
/// session, so a per-user runtime path is the right scope.
pub fn socket_path() -> PathBuf {
    if let Ok(dir) = std::env::var("XDG_RUNTIME_DIR") {
        if !dir.is_empty() {
            return PathBuf::from(dir).join("tos-face.sock");
        }
    }
    PathBuf::from("/tmp/tos-face.sock")
}

/// Commands a hotkey (or any script) can send the running face.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FaceCommand {
    TogglePrompt,
    ShowPrompt,
    HidePrompt,
}

impl FaceCommand {
    pub fn wire(self) -> &'static str {
        match self {
            Self::TogglePrompt => "toggle-prompt",
            Self::ShowPrompt => "show-prompt",
            Self::HidePrompt => "hide-prompt",
        }
    }

    pub fn parse(line: &str) -> Option<Self> {
        match line.trim() {
            "toggle" | "toggle-prompt" => Some(Self::TogglePrompt),
            "show" | "show-prompt" => Some(Self::ShowPrompt),
            "hide" | "hide-prompt" => Some(Self::HidePrompt),
            _ => None,
        }
    }
}

/// One GUI app from this host's desktop-entry catalogue — the
/// shape the face syncs to the Brain for placement decisions
/// (Architecture §26.4). The parser here is deliberately a
/// second, minimal implementation of the same catalogue rule
/// the Brain applies to its own machine: this crate does not
/// take the Brain's library as a dependency.
#[derive(Debug, Clone, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct HostApp {
    pub id: String,
    pub name: String,
    pub exec: String,
}

/// A launch directive from the Brain, forwarded by the web UI
/// over the bridge as `launch:<json>`. The shell executes it on
/// this machine; the Brain never spawns GUI apps itself.
#[derive(Debug, Clone, PartialEq, serde::Deserialize)]
pub struct LaunchDirective {
    pub id: String,
    pub app: String,
    pub exec: String,
    /// `host` (spawn locally) or `server` (spawn via waypipe).
    pub placement: String,
}

pub fn parse_launch_message(text: &str) -> Option<LaunchDirective> {
    let json = text.trim().strip_prefix("launch:")?;
    serde_json::from_str(json).ok()
}

/// Strip desktop-entry field codes (`%u`, `%f`, …) from an Exec
/// line; `%%` collapses to a literal `%`. TOS launches take no
/// files or URLs in this slice, so field codes expand to
/// nothing.
pub fn strip_field_codes(exec: &str) -> String {
    let mut out = String::with_capacity(exec.len());
    let mut chars = exec.chars();
    while let Some(c) = chars.next() {
        if c != '%' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('%') => out.push('%'),
            Some(_) => {}
            None => out.push('%'),
        }
    }
    out.trim().to_string()
}

/// Scan this host's desktop-entry catalogue: `Type=Application`
/// entries with an `Exec`, skipping `NoDisplay` / `Hidden`,
/// user directories shadowing system ones — the same rule the
/// Brain scans its own machine by.
pub fn scan_host_apps() -> Vec<HostApp> {
    let mut dirs: Vec<std::path::PathBuf> = Vec::new();
    if let Ok(home) = std::env::var("XDG_DATA_HOME") {
        if !home.is_empty() {
            dirs.push(std::path::PathBuf::from(home));
        }
    } else if let Ok(home) = std::env::var("HOME") {
        dirs.push(std::path::PathBuf::from(home).join(".local/share"));
    }
    let data_dirs = std::env::var("XDG_DATA_DIRS")
        .unwrap_or_else(|_| "/usr/local/share:/usr/share".to_string());
    for d in data_dirs.split(':') {
        if !d.is_empty() {
            dirs.push(std::path::PathBuf::from(d));
        }
    }
    let app_dirs: Vec<_> = dirs.iter().map(|d| d.join("applications")).collect();
    scan_host_apps_in(&app_dirs)
}

pub fn scan_host_apps_in(dirs: &[std::path::PathBuf]) -> Vec<HostApp> {
    let mut out: Vec<HostApp> = Vec::new();
    for dir in dirs {
        let Ok(read) = std::fs::read_dir(dir) else {
            continue;
        };
        let mut paths: Vec<_> = read.flatten().map(|e| e.path()).collect();
        paths.sort();
        for path in paths {
            if path.extension().and_then(|e| e.to_str()) != Some("desktop") {
                continue;
            }
            let Some(stem) = path.file_stem().and_then(|s| s.to_str()) else {
                continue;
            };
            if out.iter().any(|e| e.id == stem) {
                continue;
            }
            let Ok(contents) = std::fs::read_to_string(&path) else {
                continue;
            };
            if let Some(app) = parse_host_app(stem, &contents) {
                out.push(app);
            }
        }
    }
    out
}

fn parse_host_app(id: &str, contents: &str) -> Option<HostApp> {
    let mut in_entry = false;
    let mut name: Option<String> = None;
    let mut exec: Option<String> = None;
    let mut is_application = false;
    let mut hidden = false;
    for line in contents.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            in_entry = line == "[Desktop Entry]";
            continue;
        }
        if !in_entry {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        match key.trim() {
            "Type" => is_application = value.trim() == "Application",
            "Name" if name.is_none() => name = Some(value.trim().to_string()),
            "Exec" if exec.is_none() => exec = Some(value.trim().to_string()),
            "NoDisplay" | "Hidden" => {
                hidden = value.trim().eq_ignore_ascii_case("true")
            }
            _ => {}
        }
    }
    if !is_application || hidden {
        return None;
    }
    Some(HostApp {
        id: id.to_string(),
        name: name?,
        exec: exec?,
    })
}

/// The waypipe invocation for a server-display launch:
/// `waypipe ssh <target words…> <command>`. The target is the
/// face host's own configuration (the `TOS_WAYPIPE_TARGET`
/// environment variable) — an ssh destination, with any ssh
/// options its owner needs, as separate words.
pub fn waypipe_argv(target: &str, exec: &str) -> Vec<String> {
    waypipe_argv_with_args("", target, exec)
}

pub fn waypipe_argv_with_args(extra_args: &str, target: &str, exec: &str) -> Vec<String> {
    let mut argv: Vec<String> = vec!["waypipe".into()];
    argv.extend(extra_args.split_whitespace().map(str::to_string));
    argv.push("ssh".into());
    argv.extend(target.split_whitespace().map(str::to_string));
    argv.push(exec.to_string());
    argv
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_prompt_takes_the_keyboard() {
        for s in Surface::all() {
            let want = if s == Surface::Prompt {
                Keyboard::Exclusive
            } else {
                Keyboard::None
            };
            assert_eq!(spec(s).keyboard, want, "{s:?}");
        }
    }

    #[test]
    fn only_the_prompt_starts_hidden() {
        for s in Surface::all() {
            assert_eq!(spec(s).start_visible, s != Surface::Prompt, "{s:?}");
        }
    }

    #[test]
    fn background_covers_the_output_and_sits_under_everything() {
        let b = spec(Surface::Background);
        assert_eq!(b.layer, LayerKind::Background);
        assert!(b.anchor_top && b.anchor_bottom && b.anchor_left && b.anchor_right);
        assert_eq!(b.exclusive_zone, -1);
    }

    #[test]
    fn chips_are_a_top_edge_strip_that_reserves_nothing() {
        let c = spec(Surface::Chips);
        assert_eq!(c.layer, LayerKind::Top);
        assert!(c.anchor_top && c.anchor_left && c.anchor_right && !c.anchor_bottom);
        assert_eq!(c.exclusive_zone, 0);
        // Top of the screen, spanning the width: the width is
        // anchor-sized (0), never a fixed default, and the height
        // fits the three 44px touch rows plus gaps/padding.
        assert_eq!(c.default_width, 0);
        assert_eq!(c.default_height, 156);
    }

    #[test]
    fn launch_messages_parse_and_field_codes_strip() {
        let d = parse_launch_message(
            "launch:{\"id\":\"1\",\"app\":\"Firefox\",\"exec\":\"firefox %u\",\"placement\":\"host\"}",
        )
        .expect("directive parses");
        assert_eq!(d.app, "Firefox");
        assert_eq!(d.placement, "host");
        assert!(parse_launch_message("hide-prompt").is_none());
        assert!(parse_launch_message("launch:{nope").is_none());
        assert_eq!(strip_field_codes("firefox %u"), "firefox");
        assert_eq!(strip_field_codes("app --x=%f 100%%"), "app --x= 100%");
        assert_eq!(strip_field_codes("plain"), "plain");
    }

    #[test]
    fn host_app_scan_applies_the_catalogue_rule() {
        let base = std::env::temp_dir().join(format!(
            "tos-face-apps-{}",
            std::process::id()
        ));
        let dir = base.join("applications");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("firefox.desktop"),
            "[Desktop Entry]\nType=Application\nName=Firefox\nExec=firefox %u\n",
        )
        .unwrap();
        std::fs::write(
            dir.join("hidden.desktop"),
            "[Desktop Entry]\nType=Application\nName=Hidden\nExec=x\nNoDisplay=true\n",
        )
        .unwrap();
        let apps = scan_host_apps_in(&[dir]);
        std::fs::remove_dir_all(&base).ok();
        assert_eq!(apps.len(), 1);
        assert_eq!(apps[0].id, "firefox");
    }

    #[test]
    fn field_code_and_launch_edges() {
        // A trailing lone % survives; quoted args pass through.
        assert_eq!(strip_field_codes("app 100%"), "app 100%");
        assert_eq!(
            strip_field_codes("app --name \"My App\" %U"),
            "app --name \"My App\""
        );
        // Launch parsing tolerates surrounding whitespace only
        // before the prefix, and rejects other bridge traffic.
        assert!(parse_launch_message("  launch:{\"id\":\"1\",\"app\":\"A\",\"exec\":\"a\",\"placement\":\"server\"}").is_some());
        assert!(parse_launch_message("launch:").is_none());
        assert!(parse_launch_message("toggle-prompt").is_none());
    }

    #[test]
    fn host_app_scan_shadowing_and_bad_files() {
        let base = std::env::temp_dir().join(format!(
            "tos-face-apps2-{}",
            std::process::id()
        ));
        let user = base.join("user/applications");
        let sys = base.join("sys/applications");
        std::fs::create_dir_all(&user).unwrap();
        std::fs::create_dir_all(&sys).unwrap();
        std::fs::write(
            user.join("a.desktop"),
            "[Desktop Entry]\nType=Application\nName=A-user\nExec=a-user\n",
        )
        .unwrap();
        std::fs::write(
            sys.join("a.desktop"),
            "[Desktop Entry]\nType=Application\nName=A-sys\nExec=a-sys\n",
        )
        .unwrap();
        std::fs::write(sys.join("broken.desktop"), "not a desktop file").unwrap();
        std::fs::write(sys.join("notes.txt"), "ignored").unwrap();
        let apps = scan_host_apps_in(&[user, sys]);
        std::fs::remove_dir_all(&base).ok();
        assert_eq!(apps.len(), 1, "user entry shadows; broken files skipped");
        assert_eq!(apps[0].exec, "a-user");
    }

    #[test]
    fn waypipe_argv_targets_the_brain_machine() {
        let argv = waypipe_argv("tim@tkserver -p 53243", "firefox");
        assert_eq!(
            argv,
            ["waypipe", "ssh", "tim@tkserver", "-p", "53243", "firefox"]
        );
        let argv = waypipe_argv_with_args("--no-gpu", "tos@192.168.100.2", "eog");
        assert_eq!(
            argv,
            ["waypipe", "--no-gpu", "ssh", "tos@192.168.100.2", "eog"]
        );
    }

    #[test]
    fn window_titles_are_distinct_and_match_namespaces() {
        // The GNOME restacker matches on (APP_ID, window_title);
        // titles must stay distinct and stable.
        let mut titles: Vec<&str> =
            Surface::all().iter().map(|s| s.window_title()).collect();
        titles.sort();
        titles.dedup();
        assert_eq!(titles.len(), 3);
        for s in Surface::all() {
            assert_eq!(s.window_title(), s.namespace());
        }
        assert_eq!(APP_ID, "net.kellydev.tos.face.ambient");
    }

    #[test]
    fn namespaces_are_distinct() {
        let mut ns: Vec<&str> = Surface::all().iter().map(|s| s.namespace()).collect();
        ns.sort();
        ns.dedup();
        assert_eq!(ns.len(), 3);
    }

    #[test]
    fn ui_url_appends_the_surface_route() {
        assert_eq!(
            ui_url_with_brain("file:///ui/index.html", Surface::Prompt, None),
            "file:///ui/index.html?surface=prompt"
        );
        assert_eq!(
            ui_url_with_brain("http://localhost:5173/?dev=1", Surface::Chips, None),
            "http://localhost:5173/?dev=1&surface=chips"
        );
    }

    #[test]
    fn ui_url_with_brain_encodes_remote_endpoint() {
        assert_eq!(
            ui_url_with_brain(
                "http://127.0.0.1:18701/",
                Surface::Background,
                Some("wss://100.64.0.5:7001")
            ),
            "http://127.0.0.1:18701/?surface=background&brain=wss%3A%2F%2F100.64.0.5%3A7001"
        );
        assert_eq!(
            ui_url_with_brain("http://127.0.0.1:18701/", Surface::Chips, Some("   ")),
            "http://127.0.0.1:18701/?surface=chips"
        );
    }

    #[test]
    fn commands_round_trip_and_reject_garbage() {
        for c in [
            FaceCommand::TogglePrompt,
            FaceCommand::ShowPrompt,
            FaceCommand::HidePrompt,
        ] {
            assert_eq!(FaceCommand::parse(c.wire()), Some(c));
        }
        assert_eq!(FaceCommand::parse("toggle\n"), Some(FaceCommand::TogglePrompt));
        assert_eq!(FaceCommand::parse("self-destruct"), None);
        assert_eq!(FaceCommand::parse(""), None);
    }

    #[test]
    fn auth_token_path_prefers_xdg_then_home() {
        assert_eq!(
            auth_token_path_from(Some("/xdg"), Some("/home/tim")),
            Some(PathBuf::from("/xdg/tos/auth-token"))
        );
        assert_eq!(
            auth_token_path_from(None, Some("/home/tim")),
            Some(PathBuf::from("/home/tim/.config/tos/auth-token"))
        );
        assert_eq!(
            auth_token_path_from(Some("  "), Some("/home/tim")),
            Some(PathBuf::from("/home/tim/.config/tos/auth-token"))
        );
        assert_eq!(auth_token_path_from(None, None), None);
    }

    #[test]
    fn read_auth_token_trims_and_tolerates_absence() {
        let dir = std::env::temp_dir().join(format!(
            "tos-face-token-test-{}",
            std::process::id()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("auth-token");
        assert_eq!(read_auth_token(&file), None);
        std::fs::write(&file, "  s3cret\n").unwrap();
        assert_eq!(read_auth_token(&file).as_deref(), Some("s3cret"));
        std::fs::write(&file, " \n").unwrap();
        assert_eq!(read_auth_token(&file), None);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn injection_script_escapes_the_token() {
        assert_eq!(
            auth_token_injection_script("s3cret"),
            "window.__tosAuthToken = \"s3cret\";"
        );
        assert_eq!(
            auth_token_injection_script("a\"b\\c</script>"),
            "window.__tosAuthToken = \"a\\\"b\\\\c\\u003c/script>\";"
        );
    }

    #[test]
    fn socket_path_lives_in_a_user_runtime_dir() {
        let p = socket_path();
        assert!(p.ends_with("tos-face.sock"));
    }
}
