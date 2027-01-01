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

import Meta from 'gi://Meta';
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
        // MetaWindow -> {surface, priorAbove, priorSticky, signals}
        this._windows = new Map();
        // MetaWindow -> [signal ids]: windows not yet identifiable.
        // Identity (wm-class, title) can arrive after window-created,
        // so candidates are tracked from creation and adoption is
        // retried whenever identity changes.
        this._candidates = new Map();
        this._signals = [];
        this._lastFocused = null;
        this._lastFocusedSignal = 0;
        this._promptVisible = false;
        this._restacking = false;

        const display = global.display;
        this._connect(display, 'window-created', (_d, win) => this._trackSafe(win));
        // On Wayland, app_id and title can arrive at map time, after
        // window-created (on-device proof finding). Retry tracking
        // when a window maps; _track is idempotent for adopted and
        // already-candidate windows.
        this._connect(global.window_manager, 'map', (_wm, actor) => {
            const win = actor?.get_meta_window();
            if (!win)
                return;
            this._trackSafe(win);
            // Prompt summon maps its window; the actor may only
            // exist now, so wire visibility and sync from mapped
            // state here as well as from actor notifications.
            const record = this._windows.get(win);
            if (record?.surface === 'prompt') {
                try {
                    this._wirePromptActor(win, record);
                    this._syncPromptVisibility(win);
                } catch (e) {
                    console.error(`tos-ambient: prompt map sync failed: ${e}`);
                }
            }
        });
        this._connect(global.window_manager, 'destroy', (_wm, actor) => {
            const win = actor?.get_meta_window();
            const record = win ? this._windows.get(win) : null;
            if (record?.surface === 'prompt') {
                try {
                    this._onPromptVisibility(win, false);
                } catch (e) {
                    console.error(`tos-ambient: prompt destroy sync failed: ${e}`);
                }
            }
        });
        this._connect(display, 'restacked', () => this._restack());
        this._connect(display, 'notify::focus-window', () => this._onFocusChanged());
        this._connect(Main.layoutManager, 'monitors-changed', () => this._relayout());

        // Adopt windows that already exist (extension enabled after
        // the face started, or re-enabled).
        for (const actor of global.get_window_actors()) {
            const win = actor.get_meta_window();
            if (win)
                this._trackSafe(win);
        }
    }

    disable() {
        for (const [obj, id] of this._signals)
            this._disconnect(obj, id);
        this._signals = [];
        for (const [win, ids] of this._candidates) {
            for (const id of ids)
                this._disconnect(win, id);
        }
        this._candidates.clear();
        for (const [win, record] of this._windows) {
            for (const [obj, id] of record.signals)
                this._disconnect(obj, id);
            // Restore the stacking state the window had before
            // adoption, both ways: placement unmakes above for the
            // background and makes it for chips/prompt, so a window
            // that was above before adoption must be made above
            // again. Disabling must not undo state that predates us.
            if (record.priorAbove && !win.is_above())
                win.make_above();
            else if (!record.priorAbove && win.is_above())
                win.unmake_above();
            if (!record.priorSticky)
                win.unstick();
        }
        this._windows.clear();
        this._setLastFocused(null);
        this._promptVisible = false;
    }

    _connect(obj, signal, handler) {
        this._signals.push([obj, obj.connect(signal, handler)]);
    }

    // Disconnecting a signal on an object Shell has already
    // disposed throws (on-device 2027-01-01: the prompt actor is
    // gone by the time 'unmanaged' fires, so the disconnect loop
    // in _forget threw and aborted the focus return below it).
    // A disposed object's handlers are already gone; there is
    // nothing to clean up, so swallow and continue.
    _disconnect(obj, id) {
        try {
            obj.disconnect(id);
        } catch (_ignored) {
        }
    }

    _surfaceOf(win) {
        if (win.get_wm_class() !== APP_ID)
            return null;
        return SURFACES[win.get_title()] ?? null;
    }

    // Track a window from creation, before classification: subscribe
    // to identity changes first, then try to adopt. A window whose
    // title or wm-class is not populated yet stays a candidate and
    // is retried when either arrives; temporary listeners are
    // disconnected on adoption or unmanaged.
    // Adoption of one surface must never abort the others: a
    // failure adopting the prompt (on-device 2026-12-28: connecting
    // a nonexistent MetaWindow signal threw inside _adopt) left
    // chips/background unadopted when it happened in enable()'s
    // loop. Isolate and log per window.
    _trackSafe(win) {
        try {
            this._track(win);
        } catch (e) {
            console.error(`tos-ambient: adoption failed for ${win.get_title()}: ${e}`);
        }
    }

    _track(win) {
        if (this._windows.has(win))
            return;
        // A candidate whose adoption previously failed stays a
        // candidate; tracking again (e.g. on map) retries adoption.
        if (!this._candidates.has(win))
            this._addCandidate(win);
        this._adopt(win);
    }

    // Register identity-retry listeners transactionally: if a
    // connect throws, disconnect the ones already registered so
    // no orphan listeners leak.
    _addCandidate(win) {
        const ids = [];
        try {
            ids.push(win.connect('notify::title', () => this._trackSafeAdopt(win)));
            ids.push(win.connect('notify::wm-class', () => this._trackSafeAdopt(win)));
            ids.push(win.connect('unmanaged', () => this._forgetCandidate(win)));
        } catch (e) {
            for (const id of ids)
                this._disconnect(win, id);
            throw e;
        }
        this._candidates.set(win, ids);
    }

    _trackSafeAdopt(win) {
        try {
            this._adopt(win);
        } catch (e) {
            console.error(`tos-ambient: adoption failed for ${win.get_title()}: ${e}`);
        }
    }

    _forgetCandidate(win) {
        const ids = this._candidates.get(win);
        if (!ids)
            return;
        this._candidates.delete(win);
        for (const id of ids)
            this._disconnect(win, id);
    }

    // Adoption is transactional: the record enters _windows before
    // wiring/placement (handlers look it up there), so any failure
    // after that point must roll back — disconnect signals already
    // registered, remove the partial record, and restore candidate
    // tracking. Without rollback the partial record blocks every
    // retry (_windows.has(win)) and the surface stays unadopted
    // until the extension restarts. Rollback does not retry
    // synchronously; the next map or identity notification does,
    // so a persistent failure cannot spin.
    _adopt(win) {
        if (this._windows.has(win))
            return;
        const surface = this._surfaceOf(win);
        if (!surface)
            return; // stays a candidate; identity may still arrive
        const record = {
            surface,
            priorAbove: win.is_above(),
            priorSticky: win.is_on_all_workspaces(),
            signals: [],
        };
        try {
            this._forgetCandidate(win);
            this._windows.set(win, record);
            const connect = (obj, signal, handler) =>
                record.signals.push([obj, obj.connect(signal, handler)]);
            connect(win, 'unmanaged', () => this._forget(win));
            // Geometry follows the window's monitor: relayout when
            // the window is reassigned, not only on global monitor
            // changes. Placement never activates, so this cannot
            // steal focus.
            connect(win, 'notify::monitor', () => this._place(win, surface));
            // Place first: visibility wiring must never be able to
            // abort placement (it did on-device 2026-12-28).
            this._place(win, surface);
            if (surface === 'prompt') {
                // MetaWindow has no shown/hidden signals
                // (connecting them throws on MetaWindowWayland).
                // Visibility comes from the compositor actor's
                // mapped+visible state, synced here, on actor
                // notifications, and on window-manager
                // map/destroy. An unmapped actor can read
                // visible=true, so mapped is required — visible
                // alone would swallow the first summon via dedupe.
                this._wirePromptActor(win, record);
                this._syncPromptVisibility(win);
            }
        } catch (e) {
            for (const [obj, id] of record.signals)
                this._disconnect(obj, id);
            record.signals = [];
            this._windows.delete(win);
            if (!this._candidates.has(win)) {
                try {
                    this._addCandidate(win);
                } catch (candidateError) {
                    console.error(
                        `tos-ambient: candidate restore failed for ` +
                        `${win.get_title()}: ${candidateError}`);
                }
            }
            throw e;
        }
    }

    _wirePromptActor(win, record) {
        if (record.actorWired)
            return;
        const actor = win.get_compositor_private();
        if (!actor)
            return; // wired on map, when the actor exists
        record.actorWired = true;
        const connect = (obj, signal, handler) => {
            try {
                record.signals.push([obj, obj.connect(signal, handler)]);
            } catch (e) {
                console.error(`tos-ambient: prompt ${signal} connect failed: ${e}`);
            }
        };
        connect(actor, 'notify::visible', () => this._syncPromptVisibility(win));
        connect(actor, 'notify::mapped', () => this._syncPromptVisibility(win));
    }

    _syncPromptVisibility(win) {
        const actor = win.get_compositor_private();
        this._onPromptVisibility(win, !!(actor?.mapped && actor.visible));
    }

    _forget(win) {
        const record = this._windows.get(win);
        if (!record)
            return;
        this._windows.delete(win);
        for (const [obj, id] of record.signals)
            this._disconnect(obj, id);
        if (record.surface === 'prompt' && this._promptVisible) {
            // Prompt destroyed while visible: treat as dismissal.
            // Return focus to the saved window (validated, with
            // fallback) before clearing it, so focus is not left
            // stranded on a destroyed window.
            this._promptVisible = false;
            this._returnFocus();
            this._setLastFocused(null);
        }
    }

    _monitorGeometry(win) {
        const index = win.get_monitor();
        return global.display.get_monitor_geometry(index >= 0 ? index : 0);
    }

    // Geometry and stacking only. Activation belongs to summon and
    // dismiss; relayout (monitor changes, reassignment) must never
    // take keyboard focus. Every operation is guarded on current
    // state: an unconditional raise/move triggers 'restacked',
    // whose handler raising again is a self-sustaining loop
    // (on-device 2026-12-28: prompt card flickered on selection).
    _place(win, surface) {
        const geo = this._monitorGeometry(win);
        if (!win.is_on_all_workspaces())
            win.stick(); // every workspace, like a layer surface
        const height = surface === 'chips' ? CHIPS_HEIGHT : geo.height;
        if (surface === 'background') {
            if (win.is_above())
                win.unmake_above();
        } else if (!win.is_above()) {
            win.make_above();
        }
        const frame = win.get_frame_rect();
        if (frame.x !== geo.x || frame.y !== geo.y ||
            frame.width !== geo.width || frame.height !== height)
            win.move_resize_frame(false, geo.x, geo.y, geo.width, height);
        if (surface === 'background')
            this._sinkBackground(win);
        else if (surface === 'prompt' && this._promptVisible)
            this._raiseIfNeeded(win, true);
    }

    // Window actors in stacking order, bottom to top, as
    // [actor, MetaWindow] pairs. Non-window children of the
    // window group (wallpaper group, etc.) are skipped.
    _stacking() {
        const stack = [];
        for (const actor of global.window_group.get_children()) {
            const win = actor.get_meta_window?.();
            if (win)
                stack.push([actor, win]);
        }
        return stack;
    }

    // True when no window that matters is stacked above `win`.
    // With topmost=false, other TOS surfaces above are fine
    // (chips under the prompt); with topmost=true nothing may be
    // above (the prompt while visible).
    _isStackedCorrectly(win, topmost) {
        const stack = this._stacking();
        const index = stack.findIndex(([_actor, w]) => w === win);
        if (index < 0)
            return true; // not in the stack; nothing to raise
        for (let i = index + 1; i < stack.length; i++) {
            const above = stack[i][1];
            if (topmost || !this._windows.has(above))
                return false;
        }
        return true;
    }

    _raiseIfNeeded(win, topmost) {
        if (!this._isStackedCorrectly(win, topmost))
            win.raise();
    }

    // Keep the background actor immediately above the desktop
    // wallpaper (_backgroundGroup) and below every normal window.
    // Sinking to the very bottom of the window group can put it
    // under the wallpaper (on-device proof finding). No-op when
    // already in position, so 'restacked' cannot loop.
    _sinkBackground(win) {
        const actor = win.get_compositor_private();
        if (!actor || actor.get_parent() !== global.window_group)
            return;
        const children = global.window_group.get_children();
        const index = children.indexOf(actor);
        const bg = Main.layoutManager._backgroundGroup;
        if (bg && bg.get_parent() === global.window_group) {
            if (children[index - 1] !== bg)
                global.window_group.set_child_above_sibling(actor, bg);
        } else if (index !== 0) {
            global.window_group.set_child_below_sibling(actor, null);
        }
    }

    // Respond to stacking changes only when our surfaces are
    // actually out of position. Raising unconditionally here
    // re-triggers 'restacked', which raises again — the flicker
    // loop. The reentrancy guard covers synchronous re-entry.
    _restack() {
        if (this._restacking)
            return;
        this._restacking = true;
        try {
            for (const [win, record] of this._windows) {
                if (record.surface === 'background')
                    this._sinkBackground(win);
                else if (record.surface === 'chips')
                    this._raiseIfNeeded(win, false);
                else if (record.surface === 'prompt' && this._promptVisible)
                    this._raiseIfNeeded(win, true);
            }
        } finally {
            this._restacking = false;
        }
    }

    _relayout() {
        for (const [win, record] of this._windows)
            this._place(win, record.surface);
    }

    _setLastFocused(win) {
        if (this._lastFocused === win)
            return;
        if (this._lastFocused && this._lastFocusedSignal)
            this._disconnect(this._lastFocused, this._lastFocusedSignal);
        this._lastFocused = win;
        this._lastFocusedSignal = win
            ? win.connect('unmanaged', () => this._setLastFocused(null))
            : 0;
    }

    // Activate the window focus should return to. The saved window
    // is cleared on unmanaged, but validate anyway and fall back to
    // the most recent normal window that is not one of ours.
    _returnFocus() {
        let target = this._lastFocused;
        if (target && !target.get_compositor_private()) {
            this._setLastFocused(null);
            target = null;
        }
        if (!target) {
            const tabList = global.display.get_tab_list(Meta.TabList.NORMAL, null);
            target = tabList.find(win => !this._windows.has(win)) ?? null;
        }
        // Activating the already-focused window would re-trigger
        // focus notifications for no change; skip it so focus
        // handling cannot feed back into itself.
        if (target && target !== global.display.focus_window)
            target.activate(global.get_current_time());
    }

    _onFocusChanged() {
        const focused = global.display.focus_window;
        if (!focused)
            return;
        const record = this._windows.get(focused);
        if (!record) {
            this._setLastFocused(focused);
            return;
        }
        // Background and chips never hold keyboard focus; hand it
        // straight back. The prompt legitimately holds it while
        // summoned.
        if (record.surface !== 'prompt' && this._lastFocused !== focused)
            this._returnFocus();
    }

    _onPromptVisibility(win, visible) {
        if (visible === this._promptVisible)
            return;
        this._promptVisible = visible;
        if (visible)
            this._summonPrompt(win);
        else
            this._dismissPrompt();
    }

    _summonPrompt(win) {
        const focused = global.display.focus_window;
        if (focused && !this._windows.has(focused))
            this._setLastFocused(focused);
        this._raiseIfNeeded(win, true);
        if (focused !== win)
            win.activate(global.get_current_time());
    }

    _dismissPrompt() {
        this._returnFocus();
    }
}
