/**
 * Connection-state & reconnect suite — the LOCAL / REMOTE /
 * DISCONNECTED state machine, verified without a live Brain, a
 * tailnet, or a second machine.
 *
 * A scripted mock Brain (Playwright's routeWebSocket) speaks the
 * real face protocol — `cmd:<id>:<command>` requests, `res:<id>:`
 * replies, `display_snapshot:` / `display_update:` pushes and the
 * 1 Hz `heartbeat` liveness frames — to the three real ambient
 * surfaces (chips, background terminal, prompt), each loaded in
 * its own page with a controllable clock. The eight cases are the
 * eight transitions of the connection-state machine.
 *
 * Adaptations to the real codebase, recorded so the mapping from
 * the original test plan stays honest:
 *
 *  - There are no "sectors/panes" in the wire protocol. A Brain
 *    state payload carries sectors/hubs; the terminal's content
 *    is a display grid snapshot. "Remote sectors hydrate" is
 *    asserted on the state-driven chips surface (sector name +
 *    scope badge) and on the grid snapshot's rows.
 *  - The terminal is a single canvas pane (data-testid
 *    "terminal-pane" on the canvas inside "grid-terminal"), not
 *    one DOM node per pane. "No duplicate panes after resync" is
 *    asserted as exactly one pane whose rows equal the resent
 *    snapshot exactly — the snapshot is the whole truth.
 *  - The prompt input's established testid is "prompt-input"
 *    (used by the gated slice spec); it is the command-prompt
 *    input this suite drives.
 *  - The face has no live target-switch control on the ambient
 *    surfaces. The real switch mechanism is the persisted target:
 *    `setActiveWsUrl` (what the disconnect overlay's CONNECT form
 *    calls) writes localStorage `tos_remote_host`, and the store
 *    resolves its endpoint from it at load. Cases 7–8 switch via
 *    that persisted target + reload, and case 8 asserts the
 *    no-hijack property directly: after switching back to LOCAL,
 *    advancing far past every reconnect timer produces zero new
 *    connections to the remote endpoint.
 *  - A heartbeat stall does NOT start the backoff reconnect: the
 *    store's watchdog disconnects and recovery waits for a wake
 *    trigger. Case 5 asserts exactly that, including recovery via
 *    the real 'online' wake event.
 */
import { test, expect, type Browser, type BrowserContext, type Page, type WebSocketRoute } from '@playwright/test';

const FACE_URL = 'http://localhost:4173';
const LOCAL_URL = 'wss://127.0.0.1:7001';
const REMOTE_URL = 'wss://remote.tos.test:7001';

// --- Wire payloads -------------------------------------------------

interface GridSpan {
    text: string;
    fg: string;
    bg: string;
    bold: boolean;
    dim: boolean;
    italic: boolean;
    underline: boolean;
    strike: boolean;
}

function gridSnapshot(lines: string[], seq: number) {
    return {
        cols: 80,
        rows: Math.max(lines.length, 1),
        seq,
        display_offset: 0,
        cursor_col: 0,
        cursor_row: 0,
        cursor_visible: false,
        lines: lines.map((t) =>
            t
                ? [
                      {
                          text: t,
                          fg: 'fg',
                          bg: 'bg',
                          bold: false,
                          dim: false,
                          italic: false,
                          underline: false,
                          strike: false
                      } as GridSpan
                  ]
                : []
        )
    };
}

/** A full TosState payload in the shape the real Brain sends. */
function mockState(sectorNames: string[]) {
    const hub = {
        id: 'hub-1',
        mode: 'Command',
        prompt: 'tos> ',
        current_directory: '/home/tester',
        terminal_output: [],
        is_running: false,
        shell_listing: {
            path: '/home/tester',
            entries: [{ name: 'readme.txt', is_dir: false, size: 12 }],
            generation: 1
        },
        chip_filter: null,
        chips_show_hidden: false
    };
    return {
        current_level: 2,
        sectors: sectorNames.map((name, i) => ({
            id: `sector-${i}`,
            name,
            hubs: [hub],
            active_hub_index: 0,
            frozen: false,
            is_remote: false,
            disconnected: false,
            priority: 1,
            active_apps: [],
            participants: [],
            version: 1
        })),
        active_sector_index: 0,
        settings: {
            global: {
                'tos.onboarding.first_run_complete': 'true',
                'tos.onboarding.wizard_complete': 'true'
            },
            sectors: {},
            applications: {},
            ai_patterns: {}
        },
        pending_confirmation: null,
        system_log: [],
        sys_prefix: 'TOS // SYSTEM-BRAIN',
        sys_title: 'BETA-0',
        sys_status: 'BRAIN: ONLINE',
        brain_time: '12:00:00',
        active_terminal_module: 'tos-standard-rect',
        available_modules: [],
        active_shell_module: 'tos-shell-fish',
        available_shell_modules: [],
        active_ai_module: '',
        available_ai_modules: [],
        ai_behaviors: [],
        bezel_expanded: false,
        ai_default_backend: 'tos-ai-standard',
        active_theme: 'default',
        available_themes: [],
        device_profile: 'desktop',
        ai_offline_queue: [],
        active_agents: [],
        active_agent_stack: [],
        active_curators: [],
        version: 1
    };
}

// --- Mock Brain ----------------------------------------------------

/**
 * A scripted stand-in for the Brain's WebSocket endpoint.
 * `accepting=false` models an outage (new sockets are refused
 * with an abnormal close); `heartbeats=false` models a stall
 * (sockets stay open and commands are still answered, but the
 * liveness frames stop — the failure the face's 5s watchdog
 * exists to catch).
 */
class MockBrain {
    accepting = true;
    heartbeats = true;
    readonly sockets = new Set<WebSocketRoute>();
    readonly received: string[] = [];
    connections = 0;
    pageCloses = 0;
    private seq = 1;

    constructor(
        readonly state: unknown,
        public snapshotLines: string[],
        readonly sessionId = 'mock-session-1'
    ) {}

    handler = async (ws: WebSocketRoute): Promise<void> => {
        if (!this.accepting) {
            await ws.close({ code: 1006 });
            return;
        }
        this.connections += 1;
        this.sockets.add(ws);
        const heartbeat = setInterval(() => {
            if (this.heartbeats) {
                try {
                    ws.send('heartbeat');
                } catch {
                    // Socket went away mid-tick; onClose cleans up.
                }
            }
        }, 1000);
        ws.onClose(() => {
            clearInterval(heartbeat);
            this.sockets.delete(ws);
            this.pageCloses += 1;
        });
        ws.onMessage((raw) => {
            const text = typeof raw === 'string' ? raw : raw.toString();
            this.received.push(text);
            const m = /^cmd:([^:]+):([\s\S]*)$/.exec(text);
            if (!m) return;
            const [, id, command] = m;
            if (command.startsWith('get_state_delta')) {
                ws.send(`res:${id}:NO_CHANGE`);
            } else if (command.startsWith('get_state')) {
                ws.send(`res:${id}:${JSON.stringify(this.state)}`);
            } else if (command.startsWith('display_subscribe')) {
                ws.send(
                    `res:${id}:display_snapshot:${this.sessionId}:${JSON.stringify(
                        gridSnapshot(this.snapshotLines, this.seq)
                    )}`
                );
            } else {
                ws.send(`res:${id}:OK`);
            }
        });
    };

    async closeAll(code: number): Promise<void> {
        for (const ws of [...this.sockets]) {
            try {
                await ws.close({ code });
            } catch {
                // Already gone.
            }
        }
    }

    /** Push a display_update with new content, as the Brain would. */
    pushDisplayUpdate(lines: string[]): void {
        this.seq += 1;
        this.snapshotLines = lines;
        const frame = `display_update:${this.sessionId}:${JSON.stringify(gridSnapshot(lines, this.seq))}`;
        for (const ws of this.sockets) {
            try {
                ws.send(frame);
            } catch {
                // Already gone.
            }
        }
    }

    framesMatching(substr: string, since = 0): string[] {
        return this.received.slice(since).filter((f) => f.includes(substr));
    }
}

// --- Rig: the three ambient surfaces against two mock Brains ------

interface Rig {
    context: BrowserContext;
    chips: Page;
    bg: Page;
    prompt: Page;
}

async function openRig(
    browser: Browser,
    local: MockBrain,
    remote: MockBrain,
    brainParam?: string,
    opts: { waitForConnections?: boolean } = {}
): Promise<Rig> {
    const context = await browser.newContext();
    const mk = async (surface: string): Promise<Page> => {
        const page = await context.newPage();
        await page.clock.install();
        await page.routeWebSocket(LOCAL_URL, local.handler);
        await page.routeWebSocket(REMOTE_URL, remote.handler);
        const query = brainParam
            ? `?surface=${surface}&brain=${encodeURIComponent(brainParam)}`
            : `?surface=${surface}`;
        await page.goto(`${FACE_URL}/${query}`);
        return page;
    };
    const chips = await mk('chips');
    const bg = await mk('background');
    const prompt = await mk('prompt');
    if (opts.waitForConnections !== false) {
        // Pages connect at their own pace; several cases reason
        // about "the connected rig", so wait until every surface
        // actually holds a socket on the target Brain. (Skipped
        // when the target starts in an outage.)
        const target = brainParam === REMOTE_URL ? remote : local;
        await expect
            .poll(() => target.sockets.size, { timeout: 15_000 })
            .toBe(3);
    }
    return { context, chips, bg, prompt };
}

const badge = (page: Page) => page.getByTestId('connection-state-badge');

async function gridRows(page: Page): Promise<string[]> {
    return page.evaluate(() => {
        const el = document.querySelector('[data-testid="grid-terminal"]') as unknown as {
            __tosGrid?: { rowsText: () => string[] };
        } | null;
        return el?.__tosGrid?.rowsText() ?? [];
    });
}

async function fastForwardAll(rig: Rig, ms: number): Promise<void> {
    for (const page of [rig.chips, rig.bg, rig.prompt]) {
        await page.clock.fastForward(ms);
    }
}

/**
 * Advance every surface's clock until the chips badge reaches the
 * wanted state. Reconnect backoff doubles toward a 30s cap, so how
 * far the next attempt is away depends on how long the outage has
 * already lasted — step until the state lands instead of guessing
 * one fixed jump.
 */
async function fastForwardUntilBadge(rig: Rig, text: string, budgetMs = 60_000): Promise<void> {
    const step = 2_000;
    for (let advanced = 0; advanced < budgetMs; advanced += step) {
        const current = await badge(rig.chips)
            .textContent()
            .catch(() => null);
        if (current?.trim() === text) return;
        await fastForwardAll(rig, step);
    }
    await expect(badge(rig.chips)).toHaveText(text);
}

/**
 * Submit a command on the prompt surface while the Brain is
 * unreachable and assert the loud refusal: the banner shows, the
 * command is still in the prompt (refused, not dropped), and no
 * terminal_text frame ever reached the Brain.
 */
async function submitExpectRefusal(rig: Rig, brain: MockBrain, cmd: string): Promise<void> {
    const input = rig.prompt.getByTestId('prompt-input');
    const banner = rig.prompt.getByTestId('loud-refusal-banner');
    const mark = brain.received.length;
    await input.fill(cmd);
    await input.press('Enter');
    // Immediate when the store already knows it is disconnected;
    // if a reconnect attempt was mid-flight, the queued command's
    // wait expires after 5s and the same refusal lands. Advance
    // the prompt page's clock in steps until the banner shows.
    for (let i = 0; i < 24 && !(await banner.isVisible().catch(() => false)); i++) {
        await rig.prompt.clock.fastForward(500);
    }
    await expect(banner).toBeVisible();
    await expect(input).toHaveValue(cmd);
    expect(brain.framesMatching('terminal_text', mark)).toEqual([]);
}

// --- The eight transitions -----------------------------------------

test.describe('Connection-state machine — mocked Brain transitions', () => {
    test.describe.configure({ mode: 'serial' });
    test.setTimeout(180_000);

    test('case 1: DISCONNECTED → LOCAL on first connect', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER']), ['TK REMOTE GRID']);
        const rig = await openRig(browser, local, remote, LOCAL_URL);
        try {
            await expect(badge(rig.chips)).toHaveText('LOCAL');
            await expect
                .poll(async () => (await gridRows(rig.bg)).join('\n'))
                .toContain('LOCAL GRID ONLINE');
            await expect(rig.prompt.getByTestId('loud-refusal-banner')).toBeHidden();
        } finally {
            await rig.context.close();
        }
    });

    test('case 2: LOCAL → DISCONNECTED on abnormal close; prompt refuses loudly', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER']), ['TK REMOTE GRID']);
        const rig = await openRig(browser, local, remote, LOCAL_URL);
        try {
            await expect(badge(rig.chips)).toHaveText('LOCAL');

            // The Brain vanishes abnormally and stays down.
            local.accepting = false;
            await local.closeAll(1006);

            await expect(badge(rig.chips)).toHaveText('DISCONNECTED');
            await submitExpectRefusal(rig, local, 'echo TOS_MUST_NOT_RUN');
        } finally {
            await rig.context.close();
        }
    });

    test('case 3: DISCONNECTED → REMOTE when the remote Brain appears', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER', 'ARCHIVE']), ['TK REMOTE GRID', 'tkserver session']);
        remote.accepting = false; // tkserver not up yet
        const rig = await openRig(browser, local, remote, REMOTE_URL, { waitForConnections: false });
        try {
            await expect(badge(rig.chips)).toHaveText('DISCONNECTED');

            remote.accepting = true;
            await fastForwardUntilBadge(rig, 'REMOTE'); // ride out the reconnect backoff
            // The remote Brain's state hydrated the chips surface…
            await expect(rig.chips.locator('.status-label')).toHaveText('TK-SERVER');
            // …and its grid snapshot painted the terminal, no reload.
            await expect
                .poll(async () => (await gridRows(rig.bg)).join('\n'))
                .toContain('TK REMOTE GRID');
            await expect(rig.prompt.getByTestId('loud-refusal-banner')).toBeHidden();
        } finally {
            await rig.context.close();
        }
    });

    test('case 4: REMOTE → DISCONNECTED on clean close; prompt refuses loudly', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER']), ['TK REMOTE GRID']);
        const rig = await openRig(browser, local, remote, REMOTE_URL);
        try {
            await expect(badge(rig.chips)).toHaveText('REMOTE');

            remote.accepting = false;
            await remote.closeAll(1000); // clean close frame

            await expect(badge(rig.chips)).toHaveText('DISCONNECTED');
            await submitExpectRefusal(rig, remote, 'echo TOS_MUST_NOT_RUN_REMOTE');
        } finally {
            await rig.context.close();
        }
    });

    test('case 5: REMOTE → DISCONNECTED on heartbeat stall (no close frame)', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER']), ['TK REMOTE GRID']);
        const rig = await openRig(browser, local, remote, REMOTE_URL);
        try {
            await expect(badge(rig.chips)).toHaveText('REMOTE');

            // The liveness frames stop: sockets stay open and
            // commands are still answered, but no heartbeat ever
            // leaves the Brain again.
            remote.heartbeats = false;
            await fastForwardAll(rig, 6_000); // past the 5s heartbeat watchdog

            await expect(badge(rig.chips)).toHaveText('DISCONNECTED');
            // The watchdog acted on its own, on every surface:
            // the face closed the stalled sockets itself (the
            // mock never closes here).
            await expect.poll(() => remote.sockets.size).toBe(0);
            expect(remote.pageCloses).toBeGreaterThan(0);
            await submitExpectRefusal(rig, remote, 'echo TOS_STALLED');

            // A stall does not start the backoff loop — but the
            // wake trigger reconnects once the Brain speaks again.
            remote.heartbeats = true;
            await rig.chips.evaluate(() => window.dispatchEvent(new Event('online')));
            await expect(badge(rig.chips)).toHaveText('REMOTE');
        } finally {
            await rig.context.close();
        }
    });

    test('case 6: DISCONNECTED → REMOTE recovery resyncs without duplicating the pane', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER']), ['REMOTE SESSION', 'line-a']);
        const rig = await openRig(browser, local, remote, REMOTE_URL);
        try {
            await expect(badge(rig.chips)).toHaveText('REMOTE');
            await expect.poll(() => gridRows(rig.bg)).toEqual(['REMOTE SESSION', 'line-a']);

            // Live update while connected, then the Brain drops.
            remote.pushDisplayUpdate(['REMOTE SESSION', 'line-a', 'line-b']);
            await expect.poll(() => gridRows(rig.bg)).toEqual(['REMOTE SESSION', 'line-a', 'line-b']);
            remote.accepting = false;
            await remote.closeAll(1006);
            await expect(badge(rig.chips)).toHaveText('DISCONNECTED');

            // The Brain returns; backoff reconnect + resubscribe.
            remote.accepting = true;
            await fastForwardUntilBadge(rig, 'REMOTE');
            // Exactly one pane, holding exactly the resent
            // snapshot's rows — nothing duplicated, nothing stale.
            await expect(rig.bg.getByTestId('terminal-pane')).toHaveCount(1);
            await expect
                .poll(() => gridRows(rig.bg))
                .toEqual(['REMOTE SESSION', 'line-a', 'line-b']);

            // The refusal has cleared: the prompt delivers again.
            const mark = remote.received.length;
            await rig.prompt.getByTestId('prompt-input').fill('echo TOS_BACK_ONLINE');
            await rig.prompt.getByTestId('prompt-input').press('Enter');
            await expect
                .poll(() => remote.framesMatching('TOS_BACK_ONLINE', mark).length)
                .toBeGreaterThan(0);
            await expect(rig.prompt.getByTestId('loud-refusal-banner')).toBeHidden();
        } finally {
            await rig.context.close();
        }
    });

    test('case 7: LOCAL → REMOTE via the persisted target', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER']), ['TK REMOTE GRID']);
        const rig = await openRig(browser, local, remote); // default target: local
        try {
            await expect(badge(rig.chips)).toHaveText('LOCAL');
            await expect
                .poll(async () => (await gridRows(rig.bg)).join('\n'))
                .toContain('LOCAL GRID ONLINE');

            // Switch the persisted target (what setActiveWsUrl
            // writes) and reload each surface onto it.
            for (const page of [rig.chips, rig.bg, rig.prompt]) {
                await page.evaluate((url) => localStorage.setItem('tos_remote_host', url), REMOTE_URL);
                await page.reload();
            }

            await expect(badge(rig.chips)).toHaveText('REMOTE');
            await expect
                .poll(async () => (await gridRows(rig.bg)).join('\n'))
                .toContain('TK REMOTE GRID');
            // The local grid is gone, replaced — not merged.
            expect((await gridRows(rig.bg)).join('\n')).not.toContain('LOCAL GRID ONLINE');
            // And the local sockets were closed by the switch.
            await expect.poll(() => local.sockets.size).toBe(0);
        } finally {
            await rig.context.close();
        }
    });

    test('case 8: REMOTE → LOCAL via the persisted target; stale remote timers never hijack', async ({ browser }) => {
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        const remote = new MockBrain(mockState(['TK-SERVER']), ['TK REMOTE GRID']);
        const rig = await openRig(browser, local, remote);
        try {
            // Start on the remote target.
            for (const page of [rig.chips, rig.bg, rig.prompt]) {
                await page.evaluate((url) => localStorage.setItem('tos_remote_host', url), REMOTE_URL);
                await page.reload();
            }
            await expect(badge(rig.chips)).toHaveText('REMOTE');

            // Switch back to the local target.
            for (const page of [rig.chips, rig.bg, rig.prompt]) {
                await page.evaluate((url) => localStorage.setItem('tos_remote_host', url), LOCAL_URL);
                await page.reload();
            }
            await expect(badge(rig.chips)).toHaveText('LOCAL');
            await expect
                .poll(async () => (await gridRows(rig.bg)).join('\n'))
                .toContain('LOCAL GRID ONLINE');

            const remoteConnections = remote.connections;
            // Advance far past every reconnect timer (max backoff
            // is 30s), in steps small enough that the local Brain's
            // real 1 Hz heartbeats keep the 5s watchdog fed: each
            // step leaves ~2s of watchdog margin after the fake
            // jump plus the real-time tick of the wait itself.
            for (let advanced = 0; advanced < 65_000; advanced += 2_000) {
                await rig.chips.clock.fastForward(2_000);
                await rig.chips.waitForTimeout(1_100);
            }
            await expect(badge(rig.chips)).toHaveText('LOCAL');
            // No stale remote reconnect ever fired.
            expect(remote.connections).toBe(remoteConnections);
        } finally {
            await rig.context.close();
        }
    });

    test('case 9: unconfigured face presents connection setup; saving persists and authenticates first', async ({ browser }) => {
        // No saved host, no ?brain=, default loopback Brain down:
        // the prompt surface must present setup, not a dead
        // DISCONNECTED prompt.
        const local = new MockBrain(mockState(['LOCAL-SECTOR']), ['LOCAL GRID ONLINE']);
        local.accepting = false;
        const remote = new MockBrain(mockState(['TK-SERVER']), ['TK REMOTE GRID']);
        const context = await browser.newContext();
        try {
            const prompt = await context.newPage();
            await prompt.clock.install();
            await prompt.routeWebSocket(LOCAL_URL, local.handler);
            await prompt.routeWebSocket(REMOTE_URL, remote.handler);
            await prompt.goto(`${FACE_URL}/?surface=prompt`);

            const setup = prompt.getByTestId('connection-setup');
            await expect(setup).toBeVisible();
            await expect(prompt.getByTestId('setup-token')).toBeVisible();

            await prompt.getByTestId('setup-host').fill('remote.tos.test');
            await prompt.getByTestId('setup-port').fill('7001');
            await prompt.getByTestId('setup-token').fill('s3cret');
            await prompt.getByTestId('setup-connect').click();

            // Persisted for next start…
            await expect
                .poll(() =>
                    prompt.evaluate(() => [
                        localStorage.getItem('tos_remote_host'),
                        localStorage.getItem('tos_auth_token')
                    ])
                )
                .toEqual([REMOTE_URL, 's3cret']);
            // …the token is the first command on the wire…
            await expect
                .poll(() => remote.received.length)
                .toBeGreaterThan(0);
            expect(remote.received[0]).toMatch(/^cmd:[^:]+:auth:s3cret$/);
            // …and setup gives way to the prompt once connected.
            await expect(prompt.getByTestId('prompt-input')).toBeVisible();
            await expect(setup).toBeHidden();
        } finally {
            await context.close();
        }
    });
});
