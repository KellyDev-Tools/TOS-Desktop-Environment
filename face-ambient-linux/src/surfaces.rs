//! Surface specifications for the ambient face.
//!
//! Pure data and helpers — no GTK — so the slice's surface contract
//! (which layer, which anchors, who may take the keyboard) is unit
//! tested without a display. `main.rs` wires these specs to real
//! layer-shell windows.

use std::path::PathBuf;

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
            // Two 44px touch rows (entries + controls) plus gaps/padding.
            default_height: 112,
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
        // fits the two 44px touch rows plus gaps/padding.
        assert_eq!(c.default_width, 0);
        assert_eq!(c.default_height, 112);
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
