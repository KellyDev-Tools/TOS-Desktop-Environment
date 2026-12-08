{ pkgs ? import <nixpkgs> {}
, withPlaywright ? false
}:

pkgs.mkShell {
  name = "tos-dev";

  nativeBuildInputs = with pkgs; [
    pkg-config
    gnumake
    rustc
    cargo
    rustfmt
    clippy
    nodejs_latest
    python3
  ];

  buildInputs = with pkgs; [
    alsa-lib
    bubblewrap
    glib
    glib-networking
    gsettings-desktop-schemas
    gtk4
    gtk4-layer-shell
    libsoup_3
    openssl
    wayland
    wayland-protocols
    webkitgtk_6_0
  ] ++ pkgs.lib.optionals withPlaywright [
    playwright-driver.browsers
  ];

  RUST_MIN_STACK = "134217728";
  WEBKIT_DISABLE_DMABUF_RENDERER = "1";
  GIO_EXTRA_MODULES = "${pkgs.glib-networking}/lib/gio/modules";

  shellHook = ''
    export XDG_DATA_DIRS="${pkgs.gsettings-desktop-schemas}/share/gsettings-schemas/${pkgs.gsettings-desktop-schemas.name}:${pkgs.gtk4}/share/gsettings-schemas/${pkgs.gtk4.name}:''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
    ${pkgs.lib.optionalString withPlaywright ''
      export PLAYWRIGHT_BROWSERS_PATH="${pkgs.playwright-driver.browsers}"
      export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD="1"
      export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS="true"
      # Locate the exact Nix-built Chromium binary so Playwright
      # never fails on minor revision drift between the driver's
      # browsers and the @playwright/test package.
      CHROMIUM_BIN=$(find "${pkgs.playwright-driver.browsers}" -name chrome -type f 2>/dev/null | head -n 1)
      if [ -n "$CHROMIUM_BIN" ]; then
        export PLAYWRIGHT_LAUNCH_OPTIONS_EXECUTABLE_PATH="$CHROMIUM_BIN"
      fi
    ''}
    echo "[TOS] Nix dev shell ready (Rust $(rustc --version | awk '{print $2}'), Node $(node -v))"
  '';
}
