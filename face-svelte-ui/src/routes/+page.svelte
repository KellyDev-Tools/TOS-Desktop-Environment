<script lang="ts">
	import { onMount } from 'svelte';
	import { slide, scale, fade } from 'svelte/transition';
	import {
		connect, disconnect, getTosState, getConnectionState,
		getAuthError, needsConnectionSetup,
		submitCommand, sendCommand,
		splitCreate, splitClose, splitFocusDirection, splitEqualize,
		getPrediction, clearPrediction, predictCommand
	} from '$lib/stores/ipc.svelte';
	import {
		getCurrentMode, setCurrentMode,
		isSidebarLeftExpanded, isSidebarRightExpanded,
		toggleSidebarLeft, toggleSidebarRight,
		isSettingsOpen, isPortalModalOpen,
		openSettings, setSettingsTab, toggleTerminalToFront,
		getPromptMode, setPromptMode, setCurrentFps,
		type ViewMode, type PromptMode
	} from '$lib/stores/ui.svelte';

	// Ambient face surfaces (Phase 1 slice): the layer-shell host loads
	// this same build once per surface with ?surface=background|chips|prompt,
	// and each load renders only its own surface. No parameter = the full
	// app, unchanged (dev server, Electron face).
	const surface = typeof window !== 'undefined'
		? new URLSearchParams(window.location.search).get('surface')
		: null;

	// View Components
	import GlobalOverview from '$lib/components/views/GlobalOverview.svelte';
	import CommandHub from '$lib/components/views/CommandHub.svelte';
	import ApplicationFocus from '$lib/components/views/ApplicationFocus.svelte';
	import Marketplace from '$lib/components/views/Marketplace.svelte';
	import DetailInspector from '$lib/components/views/DetailInspector.svelte';
	import LogView from '$lib/components/views/LogView.svelte';

	import GridTerminal from '$lib/components/GridTerminal.svelte';
	import WarningChip from '$lib/components/WarningChip.svelte';
	import AcceleratorChips from '$lib/components/AcceleratorChips.svelte';
	import PromptInputBar from '$lib/components/PromptInputBar.svelte';

	// Module Components
	import BrainStatus from '$lib/components/modules/BrainStatus.svelte';
	import Telemetry from '$lib/components/modules/Telemetry.svelte';
	import Minimap from '$lib/components/modules/Minimap.svelte';
	import MiniLog from '$lib/components/modules/MiniLog.svelte';

	// Overlays
	import SystemOutput from '$lib/components/SystemOutput.svelte';
	import DisconnectOverlay from '$lib/components/DisconnectOverlay.svelte';
	import ConnectionSetup from '$lib/components/ConnectionSetup.svelte';
	import SettingsModal from '$lib/components/SettingsModal.svelte';
	import PortalModal from '$lib/components/PortalModal.svelte';
	import ConfirmationOverlay from '$lib/components/ConfirmationOverlay.svelte';
import PlacementChoice from '$lib/components/PlacementChoice.svelte';
import PlacementExecutor from '$lib/components/PlacementExecutor.svelte';

	const tosState = $derived(getTosState());
	const connState = $derived(getConnectionState());
	// Unconfigured or auth-refused: the prompt surface (the one
	// with the keyboard) presents connection setup instead of a
	// dead prompt.
	const showConnectionSetup = $derived(
		needsConnectionSetup() || getAuthError() !== null
	);
	const mode = $derived.by(() => {
		const m = getCurrentMode();
		console.log(`[Page] Reactive mode update: ${m}`);
		return m;
	});
	const promptMode = $derived(getPromptMode());
	const sidebarLeft = $derived(isSidebarLeftExpanded());
	const sidebarRight = $derived(isSidebarRightExpanded());
	const activeSector = $derived(tosState.sectors?.[tosState.active_sector_index]);

	// Bezel States based on Face Specification §3.1
	const bottomBezelState = $derived(
		mode === 'global' ? 'collapsed-locked' :
		mode === 'hubs' ? 'expanded' :
		mode === 'sectors' ? 'collapsed-expandable' :
		'collapsed-locked'
	);

	// Hierarchy level buttons
	const levels: { label: string; mode: ViewMode; key: string }[] = [
		{ label: 'GlobalOverview', mode: 'global', key: '1' },
		{ label: 'CommandHub', mode: 'hubs', key: '2' },
		{ label: 'ApplicationFocus', mode: 'sectors', key: '3' },
		{ label: 'DetailView', mode: 'detail', key: '4' },
		{ label: 'SystemLogs', mode: 'logs', key: 'L' },
	];

	// Prompt mode config
	const promptModes: { id: PromptMode; label: string }[] = [
		{ id: 'cmd', label: 'CMD' },
		{ id: 'search', label: 'SEARCH' },
		{ id: 'ai', label: 'AI' },
	];

	const promptPrefix = $derived(
		promptMode === 'cmd' ? 'CMD ▸' :
		promptMode === 'search' ? 'SRCH ▸' :
		'AI ▸'
	);

	const promptPlaceholder = $derived(
		promptMode === 'cmd' ? 'ENTER COMMAND...' :
		promptMode === 'search' ? 'SEARCH FILES & CONTENT...' :
		'ASK AI COPILOT...'
	);

	let cmdInput = $state('');

	import OnboardingOverlay from '$lib/components/OnboardingOverlay.svelte';
	import ExpandedBezel from '$lib/components/ExpandedBezel.svelte';
	import AmbientHint from '$lib/components/AmbientHint.svelte';
	import { bezelExpand } from '$lib/stores/ipc.svelte';

	let sessionPopoverOpen = $state(false);
	let heuristicSuggestions = $state<{ text: string, score: number, source: string }[]>([]);

	let frameCount = 0;
	let lastFpsTime = 0;
	let fpsDropSeconds = 0;
	let animFrameId: number;
	let lastFpsWarningTime = 0;

	function measureFps(now: number) {
		if (lastFpsTime === 0) lastFpsTime = now;
		frameCount++;
		
		if (now - lastFpsTime >= 1000) {
			const fps = Math.round((frameCount * 1000) / (now - lastFpsTime));
			frameCount = 0;
			lastFpsTime = now;
			setCurrentFps(fps);

			// Target is 60 FPS, alert if < 55 for > 2s
			if (fps < 55) {
				fpsDropSeconds++;
				if (fpsDropSeconds >= 2) {
					const currentTime = Date.now();
					if (currentTime - lastFpsWarningTime >= 30000) {
						console.warn(`[TOS FPS Drop] Frame rate dropped to ${fps} FPS. Suggest closing background sectors or disabling blur.`);
						lastFpsWarningTime = currentTime;
					}
					fpsDropSeconds = 0;
				}
			} else {
				fpsDropSeconds = 0;
			}
		}
		animFrameId = requestAnimationFrame(measureFps);
	}

	$effect(() => {
		const level = tosState.current_level;
		if (level === 1) {
			if (getCurrentMode() !== 'global') setCurrentMode('global');
		} else if (level === 2) {
			if (getCurrentMode() !== 'hubs') setCurrentMode('hubs');
		} else if (level === 3) {
			if (getCurrentMode() !== 'sectors') setCurrentMode('sectors');
		} else if (level === 4) {
			if (getCurrentMode() !== 'detail') setCurrentMode('detail');
		} else if (level === 5) {
			if (getCurrentMode() !== 'buffer') setCurrentMode('buffer');
		} else if (level === 6) {
			if (getCurrentMode() !== 'marketplace') setCurrentMode('marketplace');
		}
	});

	onMount(() => {
		connect();
		animFrameId = requestAnimationFrame(measureFps);

		return () => {
			disconnect();
			cancelAnimationFrame(animFrameId);
		};
	});

	async function handleSubmit(e: Event) {
		e.preventDefault();
		if (!cmdInput.trim()) return;
		const input = cmdInput;
		cmdInput = '';
		clearPrediction();

		if (promptMode === 'cmd') {
			await submitCommand(input);
		} else if (promptMode === 'search') {
			await sendCommand(`search:${input}`);
		} else if (promptMode === 'ai') {
			await sendCommand(`ai_plan:${input}`);
		}
	}

	let predictDebounce: ReturnType<typeof setTimeout>;
	async function handleInput(e: Event) {
		const target = e.target as HTMLInputElement;
		const val = target.value;
		
		if (promptMode === 'cmd' && val.length > 1) {
			const resp = await sendCommand(`heuristic_query:${val}`);
			const cleanJson = resp ? resp.split(' (')[0] : '[]';
			try {
				heuristicSuggestions = JSON.parse(cleanJson);
			} catch (err) {
				heuristicSuggestions = [];
			}

			// Ghost Text Prediction
			clearTimeout(predictDebounce);
			predictDebounce = setTimeout(() => {
				predictCommand(val);
			}, 300);
		} else {
			heuristicSuggestions = [];
			clearPrediction();
		}
	}

	function applySuggestion(suggestion: string) {
		// Simple replacement for now: find last whitespace or beginning
		const parts = cmdInput.split(' ');
		parts[parts.length - 1] = suggestion;
		cmdInput = parts.join(' ');
		heuristicSuggestions = [];
		// Re-focus
		document.getElementById('cmd-input')?.focus();
	}

	function handleLevelClick(m: ViewMode) {
		setCurrentMode(m);
		sendCommand(`set_mode:${m}`);
	}

	async function saveSession() {
		if (!activeSector) return;
		const name = prompt("ENTER SESSION NAME FOR " + activeSector.name.toUpperCase() + ":", activeSector.name.toLowerCase() + "-session");
		if (!name) return;
		const response = await sendCommand(`session_save:${activeSector.id}:${name}`);
		alert(response || "SESSION SAVED");
		sessionPopoverOpen = false;
	}

	async function exportSession() {
		if (!activeSector) return;
		const name = activeSector.name.toLowerCase() + "-session";
		const response = await sendCommand(`session_export:${activeSector.id}:${name}`);
		if (response && response.startsWith('SESSION_EXPORT: ')) {
			const json = response.substring('SESSION_EXPORT: '.length);
			const blob = new Blob([json], { type: 'application/json' });
			const url = URL.createObjectURL(blob);
			const a = document.createElement('a');
			a.href = url;
			a.download = `${name}.json`;
			a.click();
			URL.revokeObjectURL(url);
		} else {
			alert("EXPORT FAILED");
		}
		sessionPopoverOpen = false;
	}


	// View title derived from mode
	const viewTitle = $derived(
		mode === 'global' ? 'GLOBAL OVERVIEW' :
		mode === 'hubs' ? `COMMAND HUB` :
		mode === 'sectors' ? `APPLICATION FOCUS // ${activeSector?.name?.toUpperCase() || 'UNKNOWN'}` :
		mode === 'detail' ? 'DETAIL INSPECTOR // LEVEL 4' :
		mode === 'buffer' ? 'RAW DATA BUFFER // LEVEL 5' :
		mode === 'spatial' ? 'SPATIAL TOPOLOGY // 3D SHELL' :
		mode === 'logs' ? 'GLOBAL TOS LOG SECTOR' :
		'TOS'
	);

	function handleGlobalKeydown(e: KeyboardEvent) {

		// Don't intercept if typing in an input
		const tag = (e.target as HTMLElement)?.tagName;
		const isInput = tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT';

		// Escape closes modals (handled by modal components themselves)

		if (e.ctrlKey || e.metaKey) {
			// Ctrl+1-4: Switch hierarchy levels
			const levelMap: Record<string, ViewMode> = { '1': 'global', '2': 'hubs', '3': 'sectors', '4': 'detail', 'm': 'marketplace', 'l': 'logs' };
			if (levelMap[e.key]) {
				e.preventDefault();
				handleLevelClick(levelMap[e.key]);
				return;
			}

			// Ctrl+, : Open settings
			if (e.key === ',') {
				e.preventDefault();
				openSettings();
				return;
			}

			// Ctrl+/ : Focus command input
			if (e.key === '/') {
				e.preventDefault();
				document.getElementById('cmd-input')?.focus();
				return;
			}

			// Ctrl+T : Create Sector
			if (e.key === 't' && !isInput && !e.shiftKey) {
				e.preventDefault();
				sendCommand("sector_create:");
				return;
			}

			// Ctrl+Shift+T : Toggle terminal overlay
			if (e.key === 'T' && e.shiftKey && !isInput) {
				e.preventDefault();
				toggleTerminalToFront();
				return;
			}

			// Split Pane Controls (Only when not in input)
			if (!isInput) {
				if (e.key === '\\' || e.key === '-') {
					e.preventDefault();
					splitCreate();
					return;
				}

				if (e.key === 'ArrowUp') { e.preventDefault(); splitFocusDirection('Up'); return; }
				if (e.key === 'ArrowDown') { e.preventDefault(); splitFocusDirection('Down'); return; }
				if (e.key === 'ArrowLeft') { e.preventDefault(); splitFocusDirection('Left'); return; }
				if (e.key === 'ArrowRight') { e.preventDefault(); splitFocusDirection('Right'); return; }

				if (e.key === 'W' && e.shiftKey) { // Ctrl+Shift+W to avoid browser close
					e.preventDefault();
					splitClose();
					return;
				}

				if (e.key === '0') {
					e.preventDefault();
					splitEqualize();
					return;
				}
			}
		}
	}
</script>

<svelte:window onkeydown={handleGlobalKeydown} />

{#if surface === 'background'}
	<div class="surface-root surface-background">
		<GridTerminal />
	</div>
{:else if surface === 'chips'}
	<div class="surface-root surface-chips">
		<AcceleratorChips />
		<ExpandedBezel />
		<WarningChip />
	</div>
{:else if surface === 'prompt'}
	<!-- svelte-ignore a11y_click_events_have_key_events -->
	<!-- svelte-ignore a11y_no_static_element_interactions -->
	<div
		class="surface-root surface-prompt"
		onclick={(e) => {
			if (e.target === e.currentTarget) {
				const wk = (window as unknown as {
					webkit?: { messageHandlers?: { tosFace?: { postMessage: (m: string) => void } } };
				}).webkit;
				wk?.messageHandlers?.tosFace?.postMessage('hide-prompt');
				window.dispatchEvent(new CustomEvent('tos:face-command', { detail: 'hide-prompt' }));
			}
		}}
	>
		{#if showConnectionSetup}
			<div class="connection-setup-card glass-panel">
				<ConnectionSetup />
			</div>
		{:else}
			<PromptInputBar />
			<CommandHub />
			<PlacementChoice />
		{/if}
	</div>
{:else}
<div class="lcars-container">
	<!-- Cinematic Background (Removed) -->

	<!-- ═══════════ TOP BEZEL ═══════════ -->
	<header class="lcars-header">
		<div class="lcars-bar lcars-bar-top">

			<!-- Left Section: Title -->
			<div class="header-section header-left">
				<button class="bezel-btn bezel-item" title="Toggle Left Sidebar" aria-label="Toggle Left Sidebar" onclick={() => toggleSidebarLeft()}>◀</button>
				<div class="lcars-title-area">
					<span class="lcars-view-title">{viewTitle}</span>
				</div>
				
				<!-- Sector Chip with Integrated Context Controls -->
				{#if tosState.sectors[tosState.active_sector_index]}
					{@const activeSec = tosState.sectors[tosState.active_sector_index]}
					<div aria-roledescription="chip" class="sector-chip-wrapper">
						<button aria-roledescription="chip" class="sector-name-chip" onclick={() => sessionPopoverOpen = !sessionPopoverOpen}>
							<span class="live-pulse"></span>
							{activeSec.name.toUpperCase()}
						</button>
						
						<!-- Nested Context-Sensitive Controls -->
						<div class="sector-actions">
							{#if mode === 'hubs'}
								<button class="sector-action-btn" title="Split terminal pane" aria-label="Split terminal pane" onclick={() => splitCreate()}>+</button>
								<button class="sector-action-btn" title="Close focused split pane" aria-label="Close focused split pane" onclick={() => splitClose()}>−</button>
							{:else}
								<button class="sector-action-btn" title="Add Sector" aria-label="Add Sector" onclick={() => sendCommand("sector_create:")}>+</button>
								<button class="sector-action-btn" title="Close Sector" aria-label="Close Sector" onclick={() => { if (activeSector) sendCommand(`sector_close:${activeSector.id}`); }}>−</button>
							{/if}
						</div>
						
						{#if sessionPopoverOpen}
							<div class="session-popover glass-panel" transition:fade={{duration: 200}}>
								<div class="popover-header">NAMED_SESSIONS</div>
								<div class="popover-actions">
									<div class="session-list">
										<div class="session-item empty">NO_NAMED_SESSIONS</div>
									</div>
									<div class="divider"></div>
									<div class="popover-label">SESSION PERSISTENCE</div>
									<button class="popover-btn" onclick={saveSession}>
										✦ SAVE SESSION
									</button>
									<button class="popover-btn" onclick={exportSession}>
										📡 EXPORT CONTEXT
									</button>
								</div>
							</div>
						{/if}
					</div>
				{/if}
			</div>

			<!-- Center Section: Brain Status + Telemetry -->
			<div class="header-section header-center clutter-reduction">
				<BrainStatus />
				<Telemetry />
			</div>

			<!-- Right Section: System Controls -->
			<div class="header-section header-right">
				<button class="bezel-btn bezel-item" title="Toggle Terminal Overlay (Ctrl+Shift+T)" aria-label="Toggle Terminal Overlay (Ctrl+Shift+T)" onclick={() => toggleTerminalToFront()}>👁</button>
				<button class="bezel-btn bezel-item" title="Marketplace (⊞)" aria-label="Marketplace (⊞)" onclick={() => { setCurrentMode('marketplace'); sendCommand('set_mode:marketplace'); }}>⊞</button>
				<button 
					class="bezel-btn bezel-item" 
					title="Open Web Portal" aria-label="Open Web Portal" 
					onclick={() => import('$lib/stores/ui.svelte').then(m => m.openPortalModal())}
				>
					📡
				</button>
				<button class="bezel-btn bezel-item settings-btn" title="System Settings (Ctrl+,)" aria-label="System Settings (Ctrl+,)" onclick={() => openSettings()}>⚙</button>
				<button class="bezel-btn bezel-item help-btn" title="Help & Onboarding" aria-label="Help & Onboarding" onclick={() => { setSettingsTab('global'); openSettings(); }}>?</button>
				<button class="bezel-btn bezel-item" title="Toggle Right Sidebar" aria-label="Toggle Right Sidebar" onclick={() => toggleSidebarRight()}>▶</button>
			</div>

		</div>
	</header>

	<!-- ═══════════ MAIN AREA ═══════════ -->
	<main class="lcars-main">
		<!-- Left Sidebar -->
		<nav class="lcars-sidebar lcars-sidebar-left" class:expanded={sidebarLeft}>
			<div class="sidebar-top">
				{#each levels as level}
					<button
						class="lcars-btn level-btn"
						class:active={mode === level.mode}
						onclick={() => handleLevelClick(level.mode)}
					>
						{level.key}
					</button>
				{/each}
				<div class="sidebar-divider"></div>
				<button
					class="lcars-btn market-btn"
					class:active={mode === 'marketplace'}
					onclick={() => { setCurrentMode('marketplace'); sendCommand('set_mode:marketplace'); }}
					title="Marketplace (⊞)"
				>
					⊞
				</button>
			</div>
			<div class="sidebar-modules clutter-reduction">
				<Minimap />
			</div>
			<div class="sidebar-spacer"></div>
		</nav>

		<!-- Viewport -->
		<section class="lcars-content-area">
			<div class="lcars-content-bezel">
				<div class="glass-panel viewport" id="main-viewport">


					<!-- Viewport Content -->
					<div class="viewport-content" class:bezel-zoomed={tosState.bezel_expanded}>
						<DisconnectOverlay />
						<OnboardingOverlay />
						<ExpandedBezel />

						<AmbientHint 
							id="welcome" 
							text="Welcome to TOS Beta-0. Use the sidebar to navigate hierarchy levels 1–4." 
						/>
						<AmbientHint 
							id="marketplace" 
							text="Expand system capabilities via the Marketplace. Install AI behaviors and UI modules."
							targetSelector=".market-btn"
						/>
						<AmbientHint 
							id="split_panes" 
							text="Need more space? Use Ctrl+\ to split any hub into recursive panes."
						/>

						{#if connState === 'connected'}
							<SystemOutput />
							<div class="view-wrapper" in:scale={{ duration: 400, start: 0.95 }} out:scale={{ duration: 300, start: 1.05 }}>
								{#if mode === 'global'}
									<GlobalOverview />
								{:else if mode === 'hubs'}
									<CommandHub />
								{:else if mode === 'sectors'}
									<ApplicationFocus />
								{:else if mode === 'detail'}
									<DetailInspector />
								{:else if mode === 'marketplace'}
									<Marketplace />
								{:else if mode === 'buffer'}
									<div class="placeholder-view">
										<div class="placeholder-title">RAW DATA BUFFER</div>
										<div class="placeholder-sub">Level 5 — Hex Stream View</div>
									</div>
								{:else if mode === 'logs'}
									<LogView />
								{/if}
							</div>
						{/if}
					</div>
				</div>
			</div>

			<!-- ═══════════ BOTTOM BEZEL ═══════════ -->
			<!-- svelte-ignore a11y_click_events_have_key_events -->
			<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
			<footer 
				class="lcars-footer {bottomBezelState}"
				onclick={(e) => {
					// Only expand if clicking the bezel area, not the inputs/buttons
					if ((e.target as HTMLElement).classList.contains('lcars-bar') && mode !== 'detail') {
						bezelExpand();
					}
				}}
			>
				<div class="lcars-bar lcars-bar-bottom">
					<div class="lcars-input-area">
						<div class="mode-toggle-pill">
							{#each promptModes as pm}
								<button
									class="pill-btn"
									class:active={promptMode === pm.id}
									onclick={() => setPromptMode(pm.id)}
								>
									{pm.label}
								</button>
							{/each}
						</div>
						<form class="prompt-form" onsubmit={handleSubmit}>
							<span class="prompt-prefix">{promptPrefix}</span>
							<div class="cmd-input-wrapper">
								<input
									type="text"
									class="cmd-input"
									id="cmd-input"
									placeholder={promptPlaceholder}
									autocomplete="off"
									bind:value={cmdInput}
									oninput={handleInput}
									onkeydown={(e) => {
										if (e.key === 'Tab' && getPrediction()) {
											e.preventDefault();
											cmdInput += getPrediction();
											clearPrediction();
										}
									}}
									disabled={mode === 'detail'}
								/>
								{#if cmdInput && getPrediction()}
									<div class="ghost-overlay">
										<span class="invisible-text">{cmdInput}</span>
										<span class="prediction-text">{getPrediction()}</span>
									</div>
								{/if}
							</div>
						</form>
						
						{#if heuristicSuggestions.length > 0}
							<div aria-roledescription="chip" class="heuristic-chips" transition:slide={{ axis: 'y', duration: 200 }}>
								{#each heuristicSuggestions as sug}
									<button aria-roledescription="chip" class="heuristic-chip" onclick={() => applySuggestion(sug.text)}>
										<span aria-roledescription="chip" class="chip-source">{sug.source}</span>
										{sug.text}
									</button>
								{/each}
							</div>
						{/if}
					</div>
				</div>
			</footer>
		</section>

		<!-- Right Sidebar -->
		<aside class="lcars-sidebar lcars-sidebar-right" class:expanded={sidebarRight}>
			<div class="sidebar-modules clutter-reduction">
				<MiniLog />
			</div>
			<div class="sidebar-spacer"></div>
		</aside>
	</main>
</div>

<SettingsModal />
<PortalModal />
<ConfirmationOverlay />
<PlacementChoice />
{/if}

<!-- Placement directives are executed by whichever surface is
     live; the face shell dedupes by directive id (Spec §26.4). -->
<PlacementExecutor />

<style>
	/* Ambient face surfaces (Phase 1): each fills its layer-shell window.
	   Chips and prompt sit on transparent windows — no app background. */
	.surface-root {
		position: fixed;
		inset: 0;
		overflow: hidden;
	}
	.surface-chips,
	.surface-prompt {
		background: transparent;
	}
	/* Phase 1.6: the prompt surface is input-first — the independent
	   input bar sits at the top, the hub view is context below it. */
	.surface-prompt {
		display: flex;
		flex-direction: column;
		align-items: stretch;
		justify-content: flex-start;
		padding-top: 0;
	}
	/* First-run / auth-refused connection setup, centered on the
	   prompt surface in place of the prompt bar. */
	.connection-setup-card {
		margin: auto;
		width: 100%;
		max-width: 24rem;
		padding: var(--space-xl);
		box-sizing: border-box;
	}

	/* Heuristic Chips */
	.heuristic-chips {
		position: absolute;
		bottom: 100%;
		left: var(--space-md);
		right: var(--space-md);
		display: flex;
		gap: var(--space-xs);
		padding: var(--space-xs) 0;
		overflow-x: auto;
		z-index: 1000;
	}

	.heuristic-chip {
		background: rgba(247, 168, 51, 0.1);
		border: 1px solid rgba(247, 168, 51, 0.3);
		color: var(--color-primary);
		font-family: var(--font-mono);
		font-size: 0.7rem;
		padding: 4px 10px;
		border-radius: var(--radius-pill);
		cursor: pointer;
		white-space: nowrap;
		display: flex;
		align-items: center;
		gap: 6px;
		transition: all 0.2s;
	}

	.heuristic-chip:hover {
		background: var(--color-primary);
		color: #000;
	}

	.chip-source {
		font-size: 0.5rem;
		opacity: 0.6;
		font-weight: 700;
		text-transform: uppercase;
		border-right: 1px solid currentColor;
		padding-right: 6px;
	}

	/* ── Container ── */
	.lcars-container {
		width: 100vw;
		height: 100vh;
		display: flex;
		flex-direction: column;
		position: relative;
		overflow: hidden;
	}


	/* ── Top Header/Bezel ── */
	.lcars-header {
		flex-shrink: 0;
		z-index: var(--z-bezel);
	}

	.lcars-bar-top {
		display: flex;
		align-items: stretch;
		height: 2.5rem;
		background: var(--color-surface);
		border-bottom: 1px solid var(--color-border);
	}

	.header-section {
		display: flex;
		align-items: center;
		gap: var(--space-sm);
		padding: 0 var(--space-sm);
	}

	.header-left {
		flex: 1;
	}

	.header-center {
		flex: 2;
		justify-content: center;
		gap: var(--space-xl);
	}

	.header-right {
		flex: 1;
		justify-content: flex-end;
	}

	.lcars-title-area {
		display: flex;
		align-items: center;
		gap: var(--space-sm);
	}

	.lcars-prefix {
		font-family: var(--font-display);
		font-size: 0.7rem;
		font-weight: 500;
		color: var(--color-text-dim);
		letter-spacing: 0.08em;
	}

	/* ── Main Layout ── */
	.lcars-main {
		flex: 1;
		display: flex;
		min-height: 0;
		z-index: var(--z-base);
	}

	/* ── Sidebars ── */
	.lcars-sidebar {
		display: flex;
		flex-direction: column;
		width: 2.8rem;
		background: var(--color-surface);
		border-right: 1px solid var(--color-border);
		transition: width var(--transition-slow);
		overflow: hidden;
		flex-shrink: 0;
		z-index: var(--z-sidebar);
	}

	.lcars-sidebar-right {
		border-right: none;
		border-left: 1px solid var(--color-border);
	}

	.lcars-sidebar.expanded {
		width: 12rem;
	}

	.lcars-sidebar:not(.expanded) .sidebar-modules,
	.lcars-sidebar:not(.expanded) .sidebar-spacer {
		display: none;
	}

	.sidebar-top {
		display: flex;
		flex-direction: column;
		gap: 2px;
		padding: var(--space-xs);
	}

	.sidebar-modules {
		flex: 1;
		overflow-y: auto;
		overflow-x: hidden;
	}

	.sidebar-spacer {
		flex-shrink: 0;
		height: 3rem;
		background: linear-gradient(to top, var(--color-primary), var(--color-secondary));
		opacity: 0.15;
		margin: var(--space-xs);
		border-radius: var(--radius-md);
	}

	/* Hierarchy level buttons */
	.level-btn {
		width: 100%;
		padding: 0.5rem;
		font-size: 0.75rem;
		background: var(--color-surface-raised);
		color: var(--color-text-dim);
		border-radius: var(--radius-sm);
		transition: all var(--transition-fast);
	}

	.level-btn.active {
		background: var(--color-primary);
		color: #000;
		font-weight: 800;
	}

	.level-btn:hover:not(.active) {
		background: rgba(247, 168, 51, 0.12);
		color: var(--color-primary);
	}

    .sidebar-divider {
        height: 1px;
        background: rgba(255, 255, 255, 0.1);
        margin: 10px 4px;
    }

    .market-btn {
        background: rgba(92, 136, 218, 0.1) !important;
        border: 1px solid rgba(92, 136, 218, 0.2) !important;
        color: var(--color-secondary) !important;
    }

    .market-btn.active {
        background: var(--color-secondary) !important;
        color: #000 !important;
        box-shadow: 0 0 15px var(--color-secondary);
    }

	/* ── Content Area ── */
	.lcars-content-area {
		flex: 1;
		display: flex;
		flex-direction: column;
		min-width: 0;
	}
	/* ── Sector Chip & Session Popover ── */
	.sector-chip-wrapper {
		position: relative;
		margin-left: 1rem;
		display: flex;
		align-items: center;
		gap: var(--space-xs);
	}

	.sector-name-chip {
		background: rgba(255, 255, 255, 0.05);
		border: 1px solid var(--color-primary);
		color: var(--color-primary);
		font-family: var(--font-display);
		font-weight: 700;
		font-size: 0.75rem;
		padding: 4px 12px;
		border-radius: var(--radius-pill);
		display: flex;
		align-items: center;
		gap: 8px;
		cursor: pointer;
		transition: all 0.2s;
	}

	.sector-name-chip:hover {
		background: var(--color-primary);
		color: #000;
	}

	.live-pulse {
		width: 8px;
		height: 8px;
		background: var(--color-primary);
		border-radius: 50%;
		box-shadow: 0 0 10px var(--color-primary);
		animation: blink 2s infinite;
	}

	@keyframes blink {
		0%, 100% { opacity: 1; transform: scale(1); }
		50% { opacity: 0.3; transform: scale(0.8); }
	}

	.session-popover {
		position: absolute;
		top: 130%;
		left: 0;
		width: 200px;
		background: rgba(10, 10, 20, 0.95);
		border: 1px solid var(--color-border);
		border-radius: 4px;
		box-shadow: 0 10px 30px rgba(0, 0, 0, 0.5);
		z-index: 1100;
		display: flex;
		flex-direction: column;
		overflow: hidden;
		backdrop-filter: blur(20px);
	}

	.popover-header {
		background: rgba(255, 255, 255, 0.05);
		padding: 8px 12px;
		font-family: var(--font-mono);
		font-size: 0.6rem;
		font-weight: 700;
		color: var(--color-text-dim);
		border-bottom: 1px solid rgba(255, 255, 255, 0.1);
	}

	.popover-actions {
		padding: 10px;
		display: flex;
		flex-direction: column;
		gap: 5px;
	}

	.popover-btn {
		background: transparent;
		border: none;
		border-left: 3px solid var(--color-secondary);
		color: var(--color-text);
		text-align: left;
		padding: 6px 12px;
		font-family: var(--font-display);
		font-weight: 600;
		font-size: 0.7rem;
		cursor: pointer;
		transition: all 0.2s;
	}

	.popover-btn:hover {
		background: rgba(255, 255, 255, 0.1);
		border-left-width: 8px;
	}

	.divider {
		height: 1px;
		background: rgba(255, 255, 255, 0.1);
		margin: 5px 0;
	}

	.popover-label {
		font-size: 0.6rem;
		font-family: var(--font-mono);
		color: var(--color-text-muted);
		margin-bottom: 5px;
	}

	.session-list {
		max-height: 150px;
		overflow-y: auto;
	}

	.session-item.empty {
		font-size: 0.65rem;
		color: var(--color-text-dim);
		opacity: 0.5;
		font-style: italic;
		text-align: center;
		padding: 10px;
	}

	.lcars-content-bezel {
		flex: 1;
		min-height: 0;
		padding: var(--space-xs);
	}

	.viewport {
		height: 100%;
		display: flex;
		flex-direction: column;
		overflow: hidden;
		position: relative;
	}

	.lcars-view-title {
		font-family: var(--font-display);
		font-size: 0.85rem;
		font-weight: 700;
		color: var(--color-primary);
		letter-spacing: 0.08em;
		text-transform: uppercase;
	}

	.sector-actions {
		display: inline-flex;
		align-items: center;
		gap: var(--space-xs);
		margin-left: var(--space-xs);
	}

	.sector-action-btn {
		width: 1.4rem;
		height: 1.4rem;
		border-radius: 50%;
		border: 1px solid var(--color-primary);
		background: transparent;
		color: var(--color-primary);
		display: flex;
		align-items: center;
		justify-content: center;
		font-size: 0.75rem;
		font-weight: 700;
		cursor: pointer;
		transition: all 0.2s ease;
	}

	.sector-action-btn:hover {
		background: var(--color-primary);
		color: #000;
	}

	.viewport-content {
		flex: 1;
		position: relative;
		overflow: hidden;
		display: flex;
		flex-direction: column;
	}

	.view-wrapper {
		flex: 1;
		width: 100%;
		min-height: 0;
	}

	/* ── Bottom Footer/Bezel ── */
	.lcars-footer {
		flex-shrink: 0;
	}

	.lcars-bar-bottom {
		display: flex;
		align-items: stretch;
		height: 2.5rem;
		background: var(--color-surface);
		border-top: 1px solid var(--color-border);
		transition: height var(--transition-normal) cubic-bezier(0.2, 0.8, 0.2, 1);
		overflow: hidden;
	}

	/* Bottom Bezel States */
	.lcars-footer.collapsed-locked .lcars-bar-bottom {
		height: 0.5rem;
		pointer-events: none;
	}

	.lcars-footer.collapsed-expandable .lcars-bar-bottom {
		height: 0.5rem;
		cursor: row-resize;
	}

	.lcars-footer.collapsed-expandable:hover .lcars-bar-bottom,
	.lcars-footer.collapsed-expandable:focus-within .lcars-bar-bottom {
		height: 2.5rem;
	}

	.lcars-input-area {
		flex: 1;
		display: flex;
		align-items: center;
		gap: var(--space-sm);
		transition: opacity var(--transition-fast);
	}

	.lcars-footer.collapsed-locked .lcars-input-area,
	.lcars-footer.collapsed-expandable:not(:hover):not(:focus-within) .lcars-input-area {
		opacity: 0;
		pointer-events: none;
	}

	/* Mode Toggle Pill */
	.mode-toggle-pill {
		display: flex;
		border-radius: var(--radius-pill);
		overflow: hidden;
		border: 1px solid var(--color-border);
		margin-left: var(--space-sm);
		flex-shrink: 0;
	}

	.pill-btn {
		font-family: var(--font-display);
		font-size: 0.6rem;
		font-weight: 700;
		letter-spacing: 0.08em;
		padding: 0.25rem 0.6rem;
		background: transparent;
		color: var(--color-text-dim);
		border: none;
		cursor: pointer;
		transition: all var(--transition-fast);
	}

	.pill-btn:not(:last-child) {
		border-right: 1px solid var(--color-border);
	}

	.pill-btn:hover:not(.active) {
		background: rgba(255, 255, 255, 0.04);
		color: var(--color-text);
	}

	.pill-btn.active {
		background: var(--color-primary);
		color: #000;
	}

	.prompt-form {
		display: flex;
		align-items: center;
		width: 100%;
		gap: var(--space-sm);
		padding: 0 var(--space-md);
	}

	.prompt-prefix {
		font-family: var(--font-display);
		font-size: 0.7rem;
		font-weight: 700;
		color: var(--color-primary);
		letter-spacing: 0.08em;
		flex-shrink: 0;
	}

	.cmd-input {
		flex: 1;
		background: transparent;
		border: none;
		color: var(--color-text);
		font-family: var(--font-mono);
		font-size: 0.85rem;
		outline: none;
		caret-color: var(--color-primary);
	}

	.cmd-input::placeholder {
		color: var(--color-text-muted);
		font-family: var(--font-display);
		font-weight: 500;
		font-size: 0.7rem;
		letter-spacing: 0.05em;
	}

	.cmd-input-wrapper {
		flex: 1;
		position: relative;
		display: flex;
		align-items: center;
	}

	.ghost-overlay {
		position: absolute;
		left: 0;
		top: 0;
		bottom: 0;
		right: 0;
		display: flex;
		align-items: center;
		pointer-events: none;
		font-family: var(--font-mono);
		font-size: 0.85rem;
		white-space: pre;
	}

	.invisible-text {
		color: transparent;
	}

	.prediction-text {
		color: var(--color-primary);
		opacity: 0.45;
	}

	.prefix { color: var(--color-primary); }
	.input-placeholder { color: var(--color-text-dim); opacity: 0.5; font-style: italic; }

	/* ── Spatial Zoom Animations ── */
	.viewport-content {
		position: relative;
		transform-style: preserve-3d;
		perspective: 1200px;
		transition: transform 0.5s cubic-bezier(0.16, 1, 0.3, 1);
	}

	.viewport-content.bezel-zoomed {
		transform: scale(0.9) translateY(-5%);
	}

	.spatial-layer {
		position: absolute;
		inset: 0;
		transition: all 0.5s cubic-bezier(0.16, 1, 0.3, 1);
	}

	.spatial-layer.level-1 {
		z-index: 10;
	}

	.spatial-layer.level-1.zoomed {
		transform: translateZ(-200px) scale(0.95);
		opacity: 0.4;
		filter: blur(4px);
		pointer-events: none;
	}

	.spatial-layer.level-higher {
		z-index: 20;
		background: rgba(10, 10, 20, 0.7);
		backdrop-filter: blur(10px);
	}

	/* ── Placeholder Views (Detail/Buffer/Spatial) ── */
	.placeholder-view {
		display: flex;
		flex-direction: column;
		align-items: center;
		justify-content: center;
		height: 100%;
		gap: var(--space-sm);
		animation: fadeIn 0.5s ease;
	}

	.placeholder-title {
		font-family: var(--font-display);
		font-size: 1.4rem;
		font-weight: 700;
		letter-spacing: 0.12em;
		color: var(--color-primary);
	}

	.placeholder-sub {
		font-size: 0.85rem;
		color: var(--color-text-dim);
	}

	/* Archived cinematic styles removed. See docs/archive/cinematic_intro.svelte for complete details. */
</style>

