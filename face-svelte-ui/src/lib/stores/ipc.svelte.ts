/**
 * TOS IPC Bridge — WebSocket connection to the Brain.
 * Manages connection lifecycle, state synchronization, and command dispatch.
 * Uses Svelte 5 runes for reactive connection state.
 */

import { getDefaultState, normalizeHierarchyLevel, type TosState } from './tos-state.svelte';

export type ConnectionState = 'disconnected' | 'connecting' | 'connected';

// --- Reactive Singleton State ---
let connectionState = $state<ConnectionState>('disconnected');
let tosState = $state<TosState>(getDefaultState());
let lastSyncTime = $state<number>(0);
let syncLatency = $state<string>('--');

let ws: WebSocket | null = null;
let syncInterval: ReturnType<typeof setInterval> | null = null;
let reconnectTimer: ReturnType<typeof setTimeout> | null = null;

let prediction = $state<string>('');
let activeWsUrl = $state<string | null>(null);
const DEFAULT_WS_HOST = '127.0.0.1';
const DEFAULT_WS_URL = `wss://${DEFAULT_WS_HOST}:7001`;

// --- Connection auth & first-run setup ---
//
// A token is presented as the first command on every connect
// when one is available. Sources, in order: the token the local
// shell injected from the token file (`window.__tosAuthToken` —
// the co-located face authenticates automatically, no manual
// entry), then a token saved from the connection setup form
// (localStorage `tos_auth_token`). Neither = present nothing,
// for Brains that run without connection auth.
//
// `hostConfigured` records whether any host source existed at
// load (?brain=, Electron, saved localStorage). A face with no
// configured host that cannot connect is unconfigured, and the
// UI presents connection setup in-face instead of a dead
// DISCONNECTED state — env vars are overrides, not requirements.
let authError = $state<string | null>(null);
let authFailed = false;
let hostConfigured = $state<boolean>(false);

export function getAuthError(): string | null {
    return authError;
}

/** True when the local shell injected a token-file token. The
 *  setup form must not demand a token in that case. */
export function hasInjectedAuthToken(): boolean {
    if (typeof window === 'undefined') return false;
    const injected = (window as unknown as { __tosAuthToken?: unknown }).__tosAuthToken;
    return typeof injected === 'string' && injected.trim().length > 0;
}

function resolveAuthToken(): string | null {
    if (typeof window === 'undefined') return null;
    const injected = (window as unknown as { __tosAuthToken?: unknown }).__tosAuthToken;
    if (typeof injected === 'string' && injected.trim().length > 0) {
        return injected.trim();
    }
    const saved = localStorage.getItem('tos_auth_token');
    return saved && saved.trim().length > 0 ? saved.trim() : null;
}

/** Persist (or clear) the manually entered token. An injected
 *  token-file value still wins at connect time. */
export function setAuthToken(token: string): void {
    if (typeof window === 'undefined') return;
    const trimmed = token.trim();
    if (trimmed) {
        localStorage.setItem('tos_auth_token', trimmed);
    } else {
        localStorage.removeItem('tos_auth_token');
    }
    authError = null;
    authFailed = false;
}

/** Unconfigured and not connected: present connection setup.
 *  (An unconfigured face whose default loopback Brain answers
 *  needs no setup — it is simply connected.) */
export function needsConnectionSetup(): boolean {
    return !hostConfigured && connectionState !== 'connected';
}

type IpcRawListener = (message: string) => void;
const rawListeners = new Set<IpcRawListener>();

export function addRawListener(listener: IpcRawListener): void {
    rawListeners.add(listener);
}

export function removeRawListener(listener: IpcRawListener): void {
    rawListeners.delete(listener);
}

export function getPrediction(): string {
    return prediction;
}

export function clearPrediction() {
    prediction = '';
}

if (typeof window !== 'undefined') {
    const isElectron = 'tosElectron' in window;
    const queryBrain = new URLSearchParams(window.location.search).get('brain')?.trim() || null;
    let saved = localStorage.getItem('tos_remote_host');
    if (saved && saved.startsWith('ws://')) {
        saved = saved.replace('ws://', 'wss://');
        localStorage.setItem('tos_remote_host', saved);
    }
    const windowHost = window.location.hostname;
    const isLocalhost = windowHost === 'localhost' || windowHost === '127.0.0.1';
    
    if (queryBrain) {
        hostConfigured = true;
        activeWsUrl = queryBrain.startsWith('ws://') ? queryBrain.replace('ws://', 'wss://') : queryBrain;
        console.log(`[IPC] Initialized with ?brain= URL: ${activeWsUrl}`);
    } else if (isElectron) {
        hostConfigured = true;
        // Under Electron custom protocols (like tos-app://), windowHost is 'renderer'.
        // Bypass remote migration overrides completely and prioritize saved url, or fallback to wss.
        activeWsUrl = saved || 'wss://127.0.0.1:7001';
        console.log(`[IPC] Electron detected. Initialized activeWsUrl: ${activeWsUrl}`);
    } else {
        if (saved) {
            hostConfigured = true;
            // Migration: If saved is localhost but we are accessing remotely, override to current host
            try {
                const savedUrl = new URL(saved);
                const savedHost = savedUrl.hostname;
                const savedIsLocal = savedHost === 'localhost' || savedHost === '127.0.0.1';
                
                if (savedIsLocal && !isLocalhost) {
                    console.info(`[IPC] Remote access detected (${windowHost}). Overriding local saved host (${savedHost}).`);
                    activeWsUrl = `wss://${windowHost}:7001`;
                } else {
                    activeWsUrl = saved;
                }
            } catch {
                activeWsUrl = DEFAULT_WS_URL;
            }
        } else {
            activeWsUrl = DEFAULT_WS_URL;
        }
        console.log(`[IPC] Initialized with Brain URL: ${activeWsUrl}`);
    }
}

const SYNC_INTERVAL_MS = 1000;
const RECONNECT_BASE_MS = 1000;
const RECONNECT_MAX_MS = 30_000;
let reconnectAttempts = 0;
let hasConnectedBefore = false;

export function getActiveWsUrl(): string | null {
    return activeWsUrl;
}

export function setActiveWsUrl(url: string) {
    activeWsUrl = url;
    hostConfigured = true;
    if (typeof window !== 'undefined') {
        localStorage.setItem('tos_remote_host', url);
    }
    // Force reconnect if we're changing URLs
    if (connectionState !== 'disconnected') {
        disconnect();
        scheduleReconnect();
    }
}

// --- Public Reactive Getters ---
export type ConnectionScope = 'local' | 'remote' | 'disconnected';

export function getConnectionScope(): ConnectionScope {
    if (connectionState !== 'connected') return 'disconnected';
    try {
        const host = new URL(activeWsUrl ?? DEFAULT_WS_URL).hostname;
        return host === 'localhost' || host === '127.0.0.1' || host === '::1'
            ? 'local'
            : 'remote';
    } catch {
        return 'local';
    }
}

export function getConnectionState(): ConnectionState {
    return connectionState;
}

export function getTosState(): TosState {
    return tosState;
}

export function getSyncLatency(): string {
    return syncLatency;
}

// --- IPC Command Dispatch ---

// --- Internal Command Queue ---
let commandQueue: Promise<any> = Promise.resolve();

/**
 * Send a command to the Brain and return the response.
 * Returns null if not connected.
 * 
 * NOTE: This is wrapped in a sequential queue to prevent overlapping 
 * commands from stealing each other's responses (since the Brain
 * currently sends a single line in response to a single-line request).
 */
// Commands offered while the socket is still connecting wait
// for it, in queue order: input typed at a face that is still
// connecting (or reconnecting) is type-ahead, not noise to
// discard. A terminal that silently eats keystrokes typed a
// moment too early is broken; the wait is bounded by the same
// 5s the response wait uses.
let openWaiters: Array<(sock: WebSocket | null) => void> = [];

function waitForOpen(timeoutMs: number): Promise<WebSocket | null> {
    if (ws && ws.readyState === WebSocket.OPEN && connectionState === 'connected') {
        return Promise.resolve(ws);
    }
    // Auth refused: fail loudly at once instead of burning the
    // connect wait behind the refusal.
    if (authFailed) return Promise.resolve(null);
    return new Promise((resolve) => {
        const waiter = (sock: WebSocket | null) => {
            clearTimeout(timer);
            resolve(sock);
        };
        const timer = setTimeout(() => {
            openWaiters = openWaiters.filter((w) => w !== waiter);
            resolve(null);
        }, timeoutMs);
        openWaiters.push(waiter);
    });
}

export function sendCommand(cmd: string): Promise<string | null> {
    const runCommand = async (): Promise<string | null> => {
        const activeWs = await waitForOpen(5000);
        if (!activeWs) {
            console.warn('[IPC] Cannot send — not connected.');
            return null;
        }
        return new Promise((resolve) => {
            const id = Math.random().toString(36).substring(7);
            const handler = (event: MessageEvent) => {
                console.log(`[IPC] Received: ${event.data.substring(0, 50)}...`);
                if (typeof event.data === 'string' && event.data.startsWith(`res:${id}:`)) {
                    activeWs.removeEventListener('message', handler);
                    const response = event.data.substring(id.length + 5);

                    if (response.startsWith('ERROR: authentication')) {
                        failAuth(response);
                    }

                    if (response === 'CONFIRMATION_REQUIRED') {
                        sendCommand('get_state_delta:' + tosState.version).then(res => {
                            if (res && res !== 'NO_CHANGE') {
                                handleStateDelta(res);
                            }
                        });
                    }
                    resolve(response);            
                }
            };
            activeWs.addEventListener('message', handler);
            activeWs.send(`cmd:${id}:${cmd}`);

            // Timeout after 5s
            setTimeout(() => {
                activeWs.removeEventListener('message', handler);
                resolve(null);
            }, 5000);
        });
    };

    const next = commandQueue.then(() => runCommand());
    commandQueue = next.then(() => { }).catch(() => { });

    return next.then(res => {
        if (!res) return null;
        return res;
    }).catch(() => null);
}

// --- State Synchronization & Pushed Heartbeats (1Hz) ---
let heartbeatTimer: ReturnType<typeof setTimeout> | null = null;
const HEARTBEAT_TIMEOUT_MS = 5000;

function handleStateDelta(payload: string) {
    try {
        const parsed = JSON.parse(payload) as TosState;
        parsed.current_level = normalizeHierarchyLevel(parsed.current_level);
        Object.assign(tosState, parsed);
        lastSyncTime = Date.now();
        resetHeartbeat();
    } catch (e) {
        console.error('[IPC] Failed to parse state:', e);
    }
}

function resetHeartbeat() {
    if (heartbeatTimer) clearTimeout(heartbeatTimer);
    heartbeatTimer = setTimeout(() => {
        console.warn('[IPC] Heartbeat lost (5s without state_delta). Disconnecting...');
        disconnect();
    }, HEARTBEAT_TIMEOUT_MS);
}

/** Auth was refused: surface it loudly and stop the reconnect
 *  loop — a wrong or missing token will not fix itself, and
 *  hammering the Brain with it helps no one. Explicit connect
 *  (setup form) or a wake event retries. */
function failAuth(response: string): void {
    if (authFailed) return;
    authFailed = true;
    authError = response.includes('authentication required')
        ? 'Brain requires an auth token — enter it in connection setup.'
        : 'Brain rejected the auth token — check it matches the Brain\'s configured token.';
    console.warn('[IPC] Authentication refused; not reconnecting until setup changes.');
    if (reconnectTimer) {
        clearTimeout(reconnectTimer);
        reconnectTimer = null;
    }
    cleanup();
    try {
        ws?.close();
    } catch {}
    ws = null;
    // Queued commands fail loudly now, not after their timeouts.
    const waiters = openWaiters;
    openWaiters = [];
    waiters.forEach((w) => w(null));
}

/** Present the token as the first command on a fresh socket,
 *  ahead of the sequential queue. Resolves true when the Brain
 *  accepted it (or no token is available to present). */
function authenticate(sock: WebSocket): Promise<boolean> {
    const token = resolveAuthToken();
    if (!token) return Promise.resolve(true);
    return new Promise((resolve) => {
        const id = Math.random().toString(36).substring(7);
        const timer = setTimeout(() => {
            sock.removeEventListener('message', handler);
            failAuth('ERROR: authentication failed — no answer');
            resolve(false);
        }, 5000);
        const handler = (event: MessageEvent) => {
            if (typeof event.data === 'string' && event.data.startsWith(`res:${id}:`)) {
                clearTimeout(timer);
                sock.removeEventListener('message', handler);
                const response = event.data.substring(id.length + 5);
                if (response.startsWith('ERROR')) {
                    failAuth(response);
                    resolve(false);
                } else {
                    resolve(true);
                }
            }
        };
        sock.addEventListener('message', handler);
        sock.send(`cmd:${id}:auth:${token}`);
    });
}

// --- WebSocket Lifecycle ---

export function connect(customUrl?: string): void {
    // An explicit target (connection setup) wins over an
    // in-flight attempt to the old target; a bare connect()
    // during connecting is a no-op.
    if (!customUrl && ws && ws.readyState === WebSocket.OPEN && connectionState === 'connected') return;
    if (!customUrl && connectionState === 'connecting') return;
    // Explicit connect is the retry after an auth refusal.
    authFailed = false;
    authError = null;
    if (customUrl && connectionState === 'connecting') {
        disconnect();
    }

    if (!customUrl && typeof window !== 'undefined' && 'tosElectron' in window) {
        const electron = (window as any).tosElectron;
        connectionState = 'connecting';
        electron.getBrainUrl().then((url: string) => {
            if (url) {
                console.info(`[IPC] Connecting to Electron-provided Brain URL: ${url}`);
                activeWsUrl = url;
                proceedConnect(url);
            } else {
                proceedConnect(activeWsUrl || DEFAULT_WS_URL);
            }
        }).catch((err: any) => {
            console.error('[IPC] Failed to get Brain URL from Electron:', err);
            proceedConnect(activeWsUrl || DEFAULT_WS_URL);
        });
        return;
    }

    if (customUrl) {
        setActiveWsUrl(customUrl);
    }
    proceedConnect(activeWsUrl || DEFAULT_WS_URL);
}

function proceedConnect(targetUrl: string): void {
    if (ws && ws.readyState === WebSocket.OPEN) return;

    if (ws) {
        try {
            ws.close();
        } catch {}
        ws = null;
    }

    connectionState = 'connecting';
    console.log('[IPC] Connecting to Brain...', targetUrl);

    try {
        ws = new WebSocket(targetUrl);
    } catch (err) {
        console.error('[IPC] Failed to create WebSocket:', err);
        connectionState = 'disconnected';
        scheduleReconnect();
        return;
    }
    const sock = ws;

    ws.onopen = async () => {
        // Auth first, ahead of the queue: queued type-ahead waits
        // and the state reads 'connecting' until the Brain
        // accepts the token.
        const sock = ws;
        if (!sock) return;
        const authed = await authenticate(sock);
        if (!authed || ws !== sock) return;
        authError = null;
        connectionState = 'connected';
        reconnectAttempts = 0;
        const waiters = openWaiters;
        openWaiters = [];
        waiters.forEach((w) => w(ws));
        console.log('[IPC] ✅ Connected to Brain');

        if (hasConnectedBefore) {
            // A reconnect, not the first connect. Raw listeners use
            // this to resubscribe to the Brain's display state —
            // the fresh snapshot is the whole truth, replacing the
            // frozen pre-drop content. Dispatched synchronously
            // here, before any update can arrive.
            rawListeners.forEach((listener) => {
                try {
                    listener('tos:reconnected');
                } catch (e) {
                    console.error('[IPC] Raw listener error:', e);
                }
            });
        }
        hasConnectedBefore = true;

        // Immediate first sync to get full state, which also starts the heartbeat
        sendCommand('get_state:').then(res => {
            if (res && typeof res === 'string') {
                handleStateDelta(res);
            }
        });

        // Describe this face's host to the Brain for placement
        // routing (Architecture §26.4). Re-sent on every
        // (re)connect; the Brain's copy is its to replace.
        void syncHostApps();

        // Setup global passive listener for pushed state_delta
        ws!.onmessage = (event) => {
            if (typeof event.data === 'string') {
                // Dispatch to raw listeners first
                rawListeners.forEach(listener => {
                    try {
                        listener(event.data);
                    } catch (e) {
                        console.error('[IPC] Raw listener error:', e);
                    }
                });

                if (event.data === 'heartbeat') {
                    lastSyncTime = Date.now();
                    resetHeartbeat();
                } else if (event.data.startsWith('state_delta:')) {
                    handleStateDelta(event.data.substring(12));
                } else if (event.data.startsWith('ai_prediction_received:')) {
                    prediction = event.data.substring(23);
                }
            }
        };
    };

    ws.onclose = () => {
        // A stale socket (replaced by an explicit connect to a
        // new target) must not clobber the live connection.
        if (ws !== sock) return;
        console.warn('[IPC] Connection closed');
        cleanup();
        if (!authFailed) scheduleReconnect();
    };

    ws.onerror = (err) => {
        if (ws !== sock) return;
        console.error('[IPC] WebSocket error:', err);
        // onclose will fire after onerror, which handles cleanup
    };
}

export function disconnect(): void {
    if (reconnectTimer) {
        clearTimeout(reconnectTimer);
        reconnectTimer = null;
    }
    cleanup();
    ws?.close();
    ws = null;
}

function cleanup(): void {
    connectionState = 'disconnected';
    if (heartbeatTimer) {
        clearTimeout(heartbeatTimer);
        heartbeatTimer = null;
    }
}

function scheduleReconnect(): void {
    if (reconnectTimer) return;
    // Exponential backoff with jitter: 1s, 2s, 4s, … capped at 30s.
    // A fixed 2s retry hammers a down Brain and drains a laptop on
    // a dropped network; the cap keeps recovery prompt after sleep.
    const backoff = Math.min(RECONNECT_BASE_MS * 2 ** reconnectAttempts, RECONNECT_MAX_MS);
    const delay = backoff * (0.8 + Math.random() * 0.4);
    reconnectAttempts += 1;
    reconnectTimer = setTimeout(() => {
        reconnectTimer = null;
        connect();
    }, delay);
}

// Wake triggers: sleep/wake and network returns often leave a
// half-open socket and a pending backoff timer. On 'online' or on
// the face becoming visible again, retry immediately instead of
// waiting out the backoff.
if (typeof window !== 'undefined') {
    const wakeReconnect = () => {
        if (connectionState !== 'disconnected') return;
        if (reconnectTimer) {
            clearTimeout(reconnectTimer);
            reconnectTimer = null;
        }
        reconnectAttempts = 0;
        // Wake is a bounded retry (the Brain's token may have
        // been fixed since the refusal), not a hammer loop.
        authFailed = false;
        connect();
    };
    window.addEventListener('online', wakeReconnect);
    document.addEventListener('visibilitychange', () => {
        if (document.visibilityState === 'visible') wakeReconnect();
    });
}

// --- Convenience Helpers ---

export async function submitCommand(cmd: string): Promise<string | null> {
    return sendCommand(`prompt_submit:${cmd}`);
}

export const systemReset = () => sendCommand('system_reset');

export const processInspect = (pid: string) => sendCommand(`process_inspect:${pid}`);
export const getBuffer = (pid: string) => sendCommand(`get_buffer:${pid}`);

export async function predictCommand(partial: string): Promise<void> {
    await sendCommand(`ai_predict_command:${partial}`);
}

export async function setMode(mode: string): Promise<void> {
    await sendCommand(`set_mode:${mode}`);
}

export async function switchSector(index: number): Promise<void> {
    await sendCommand(`set_active_sector:${index}`);
}

export async function setSetting(key: string, value: string): Promise<void> {
    await sendCommand(`set_setting:${key};${value}`);
}

export async function createPortal(): Promise<string | null> {
    return sendCommand('portal_create');
}

export async function revokePortal(token: string): Promise<void> {
    await sendCommand(`portal_revoke:${token}`);
}

// --- Split Layout Helpers ---

export async function splitCreate(w?: number, h?: number): Promise<void> {
    const payload = (w && h) ? `${w};${h}` : '';
    await sendCommand(`split_create:${payload}`);
}

export async function splitClose(paneId?: string): Promise<void> {
    const payload = paneId || '';
    await sendCommand(`split_close:${payload}`);
}

export async function splitFocus(paneId: string): Promise<void> {
    await sendCommand(`split_focus:${paneId}`);
}

export async function splitFocusDirection(dir: 'Up' | 'Down' | 'Left' | 'Right'): Promise<void> {
    await sendCommand(`split_focus_direction:${dir}`);
}

export async function splitResize(paneId: string, weight: number): Promise<void> {
    await sendCommand(`split_resize:${paneId};${weight}`);
}

export async function splitEqualize(): Promise<void> {
    await sendCommand('split_equalize');
}

export async function splitFullscreen(paneId?: string): Promise<void> {
    const payload = paneId || '';
    await sendCommand(`split_fullscreen:${payload}`);
}

export async function splitFullscreenExit(): Promise<void> {
    await sendCommand('split_fullscreen_exit');
}

export async function splitSwap(paneA?: string, paneB?: string): Promise<void> {
    const payload = (paneA && paneB) ? `${paneA};${paneB}` : '';
    await sendCommand(`split_swap:${payload}`);
}

export async function splitDetachContext(): Promise<void> {
    await sendCommand('split_detach:context');
}

export async function splitDetachFresh(): Promise<void> {
    await sendCommand('split_detach:fresh');
}

// --- Onboarding Helpers ---

export async function onboardingSkipCinematic(): Promise<void> {
    await sendCommand('onboarding_skip_cinematic');
}

export async function onboardingSkipTour(): Promise<void> {
    await sendCommand('onboarding_skip_tour');
}

export async function onboardingAdvanceStep(step?: number): Promise<void> {
    const payload = step !== undefined ? `${step}` : '';
    await sendCommand(`onboarding_advance_step:${payload}`);
}

export async function onboardingHintDismiss(id: string): Promise<void> {
    await sendCommand(`onboarding_hint_dismiss:${id}`);
}

export async function onboardingHintsSuppress(): Promise<void> {
    await sendCommand('onboarding_hints_suppress');
}

export async function onboardingReplayTour(): Promise<void> {
    await sendCommand('onboarding_replay_tour');
}

export async function onboardingResetHints(): Promise<void> {
    await sendCommand('onboarding_reset_hints');
}

// --- Bezel Helpers ---

export async function bezelExpand(): Promise<void> {
    await sendCommand('bezel_expand');
}

export async function bezelCollapse(): Promise<void> {
    await sendCommand('bezel_collapse');
}

export async function bezelOutputAction(action: string): Promise<void> {
    await sendCommand(`bezel_output_action:${action}`);
}

export async function bezelPanePromote(): Promise<void> {
    await sendCommand('bezel_pane_promote');
}

export async function bezelSwipe(dir: 'Left' | 'Right'): Promise<void> {
    await sendCommand(`bezel_swipe:${dir}`);
}

// --- Marketplace Helpers ---

export async function marketplaceGetHome(): Promise<any> {
    const raw = await sendCommand('marketplace_home:');
    return raw ? JSON.parse(raw) : null;
}

export async function marketplaceGetCategory(id: string): Promise<any> {
    const raw = await sendCommand(`marketplace_category:${id}`);
    return raw ? JSON.parse(raw) : null;
}

export async function marketplaceGetDetail(id: string): Promise<any> {
    const raw = await sendCommand(`marketplace_detail:${id}`);
    return raw ? JSON.parse(raw) : null;
}

export async function marketplaceInstall(id: string): Promise<string | null> {
    return sendCommand(`marketplace_install:${id}`);
}

export async function marketplaceGetStatus(id: string): Promise<any> {
    const raw = await sendCommand(`marketplace_status:${id}`);
    return raw ? JSON.parse(raw) : null;
}

export async function marketplaceSearchAi(query: string): Promise<any> {
    const raw = await sendCommand(`marketplace_search_ai:${query}`);
    return raw ? JSON.parse(raw) : null;
}

export async function marketplaceInstallCancel(id: string): Promise<void> {
    await sendCommand(`marketplace_install_cancel:${id}`);
}

// --- Trust Confirmation Helpers ---

export async function confirmationAccept(id: string): Promise<void> {
    await sendCommand(`confirmation_accept:${id}`);
}

export async function confirmationReject(id: string): Promise<void> {
    await sendCommand(`confirmation_reject:${id}`);
}

// --- Placement Helpers (Architecture §26.4) ---

/** A face describes its own host's GUI app catalogue to the
 * Brain, which routes placement from it. The catalogue is
 * injected by the face's shell as `window.__tosHostApps`; a
 * face without a shell (browser dev) syncs nothing and host
 * placement simply has no data to decide from. */
export async function syncHostApps(): Promise<void> {
    const w = window as unknown as {
        __tosHostApps?: { id: string; name: string; exec: string }[];
    };
    const apps = w.__tosHostApps;
    if (Array.isArray(apps) && apps.length > 0) {
        await sendCommand(`placement_sync_apps:${JSON.stringify(apps)}`);
    }
}

/** Route a typed prompt submission through placement
 * (Architecture §26.4). Resolves to the Brain's answer:
 * 'SESSION' when the submission is not a GUI launch — the
 * caller then treats it as a terminal submission, as it did
 * before placement existed — or a LAUNCHED:/PLACEMENT_PENDING:
 * answer when the Brain has taken the launch. */
export async function promptLaunch(cmd: string): Promise<string | null> {
    return sendCommand(`prompt_launch:${cmd}`);
}

export async function placementChoose(id: string, side: 'host' | 'server'): Promise<void> {
    await sendCommand(`placement_choose:${id};${side}`);
}

export async function placementRelaunch(id: string): Promise<void> {
    await sendCommand(`placement_relaunch:${id}`);
}

// --- Directory Helpers ---

export async function dirPickFile(index: number): Promise<void> {
    await sendCommand(`dir_pick_file:${index}`);
}

export async function dirPickDir(index: number): Promise<void> {
    await sendCommand(`dir_pick_dir:${index}`);
}

export async function dirNavigate(path: string): Promise<void> {
    await sendCommand(`dir_navigate:${path}`);
}

// --- Terminal Input Helpers ---
//
// The accelerator chips and the prompt surface's input act on the
// terminal by *typing into it* — the terminal stays a completely
// normal terminal, and a chip tap is indistinguishable from the
// user typing the same text. Faces send input uninterpreted: text
// as text, keys as raw key events. The Brain encodes both into
// PTY bytes against the emulation state it owns (Architecture
// §26.3) — no face encodes input.

/** A raw key event in the capturer's own terms. */
export interface TerminalKeyEvent {
    key: string;
    code?: string;
    ctrl?: boolean;
    alt?: boolean;
    shift?: boolean;
    session?: string;
}

/** Send one raw key event to the Brain for encoding. */
export async function sendTerminalKey(ev: TerminalKeyEvent): Promise<void> {
    await sendCommand(`terminal_key:${JSON.stringify(ev)}`);
}

/** Type text into the terminal exactly as if the user typed it. */
export async function sendTerminalText(text: string): Promise<void> {
    await sendCommand(`terminal_text:${JSON.stringify({ text })}`);
}

/**
 * Type a command into the terminal and run it. One protocol
 * command with `submit`: the Brain sends the text and its Enter
 * together, so a face that navigates or closes right after a
 * chip tap cannot strand an unsubmitted command on the line.
 */
export async function sendTerminalCommand(command: string): Promise<string | null> {
    return sendCommand(`terminal_text:${JSON.stringify({ text: command, submit: true })}`);
}

/** Single-quote a string for safe typing into a POSIX shell. */
export function shellQuote(text: string): string {
    return `'${text.replace(/'/g, `'\\''`)}'`;
}

/**
 * Generic IPC sender used by some legacy or high-level components.
 * Formats as "method:payload" and dispatches via sendCommand.
 */
export async function sendIpc(method: string, payload: any): Promise<string | null> {
    const data = typeof payload === 'string' ? payload : JSON.stringify(payload);
    return sendCommand(`${method}:${data}`);
}
