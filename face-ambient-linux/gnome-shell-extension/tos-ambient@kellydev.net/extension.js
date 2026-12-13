// TOS Ambient — GNOME Shell restacker.
//
// Mutter does not implement wlr-layer-shell, so on GNOME the three
// ambient-face windows arrive as ordinary toplevels. This extension
// is a thin host adapter: it only places those existing windows —
// background below everything, chips above at the top edge, prompt
// above all while visible. It renders nothing, connects to no
// Brain, and knows nothing about chip content. The face itself is
// the same Svelte UI every other host shows.
//
// Identity contract (face-ambient-linux/src/surfaces.rs): all three
// windows carry app id `net.kellydev.tos.face.ambient`; the surface
// is the window title — `tos-background`, `tos-chips`, `tos-prompt`.

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const APP_ID = 'net.kellydev.tos.face.ambient';
const CHIPS_HEIGHT = 156;

const SURFACES = {
    'tos-background': 'background',
    'tos-chips': 'chips',
    'tos-prompt': 'prompt',
};

export default class TosAmbientExtension extends Extension {
    enable() {
        this._windows = new Map(); // MetaWindow -> surface name
        this._signals = [];
        this._lastFocused = null;

        const display = global.display;
        this._connect(display, 'window-created', (_d, win) => this._adopt(win));
        this._connect(display, 'restacked', () => this._restack());
        this._connect(display, 'notify::focus-window', () => this._onFocusChanged());
        this._connect(Main.layoutManager, 'monitors-changed', () => this._relayout());

        // Adopt windows that already exist (extension enabled after
        // the face started, or re-enabled).
        for (const actor of global.get_window_actors()) {
            const win = actor.get_meta_window();
            if (win)
                this._adopt(win);
        }
    }

    disable() {
        for (const [obj, id] of this._signals)
            obj.disconnect(id);
        this._signals = [];
        for (const win of this._windows.keys()) {
            win.unmake_above();
            win.unstick();
        }
        this._windows.clear();
        this._lastFocused = null;
    }

    _connect(obj, signal, handler) {
        this._signals.push([obj, obj.connect(signal, handler)]);
    }

    _surfaceOf(win) {
        if (win.get_wm_class() !== APP_ID)
            return null;
        return SURFACES[win.get_title()] ?? null;
    }

    _adopt(win) {
        if (this._windows.has(win))
            return;
        const surface = this._surfaceOf(win);
        if (!surface)
            return;
        this._windows.set(win, surface);
        this._connect(win, 'unmanaged', () => this._windows.delete(win));
        this._connect(win, 'notify::title', () => {
            // Titles are set at creation; if one arrives late, the
            // window may only now be identifiable.
            if (!this._windows.has(win))
                this._adopt(win);
        });
        if (surface === 'prompt') {
            const actor = win.get_compositor_private();
            if (actor) {
                this._connect(actor, 'notify::visible', () => {
                    if (actor.visible)
                        this._summonPrompt(win);
                    else
                        this._dismissPrompt(win);
                });
            }
        }
        this._place(win, surface);
    }

    _monitorGeometry(win) {
        const index = win.get_monitor();
        return global.display.get_monitor_geometry(index >= 0 ? index : 0);
    }

    _place(win, surface) {
        const geo = this._monitorGeometry(win);
        win.stick(); // every workspace, like a layer surface
        if (surface === 'background') {
            win.unmake_above();
            win.move_resize_frame(false, geo.x, geo.y, geo.width, geo.height);
            this._sinkBackground(win);
        } else if (surface === 'chips') {
            win.make_above();
            win.move_resize_frame(false, geo.x, geo.y, geo.width, CHIPS_HEIGHT);
        } else if (surface === 'prompt') {
            win.make_above();
            win.move_resize_frame(false, geo.x, geo.y, geo.width, geo.height);
            if (win.get_compositor_private()?.visible)
                this._summonPrompt(win);
        }
    }

    // Keep the background actor at the bottom of the window group:
    // above the wallpaper, below every normal window.
    _sinkBackground(win) {
        const actor = win.get_compositor_private();
        if (actor && actor.get_parent() === global.window_group)
            global.window_group.set_child_below_sibling(actor, null);
    }

    _restack() {
        for (const [win, surface] of this._windows) {
            if (surface === 'background')
                this._sinkBackground(win);
            else if (surface === 'chips')
                win.raise();
            else if (surface === 'prompt' && win.get_compositor_private()?.visible)
                win.raise();
        }
    }

    _relayout() {
        for (const [win, surface] of this._windows)
            this._place(win, surface);
    }

    _onFocusChanged() {
        const focused = global.display.focus_window;
        if (!focused)
            return;
        const surface = this._windows.get(focused);
        if (!surface) {
            this._lastFocused = focused;
            return;
        }
        // Background and chips never hold keyboard focus; hand it
        // straight back. The prompt legitimately holds it while
        // summoned.
        if (surface !== 'prompt' && this._lastFocused &&
            this._lastFocused !== focused)
            this._lastFocused.activate(global.get_current_time());
    }

    _summonPrompt(win) {
        const focused = global.display.focus_window;
        if (focused && !this._windows.has(focused))
            this._lastFocused = focused;
        win.raise();
        win.activate(global.get_current_time());
    }

    _dismissPrompt(_win) {
        if (this._lastFocused)
            this._lastFocused.activate(global.get_current_time());
    }
}
