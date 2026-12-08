<script lang="ts">
	// Phase 1.6 — accelerator chips: a touch-friendly overlay whose
	// whole job is access + reduced typing. The terminal stays a
	// completely normal terminal; these chips are generated from
	// context the Brain already holds (the shell hub's directory
	// listing, refreshed by the Brain on cwd change and on command
	// completion) and tapping one types into the terminal for you:
	// a directory chip runs `cd`, a file chip inserts the file's
	// name, a breadcrumb chip cds to that ancestor.
	//
	// Phase 1.7 — dynamic chips: the panel reacts while you type.
	// The Brain tracks the shell's input line and publishes the
	// fragment being typed (hub.chip_filter); the strip narrows
	// to matching entries until the line is submitted or cleared.
	// Dotfiles are hidden by default (like `ls`); the strip's own
	// `.*` switch flips hub.chips_show_hidden in the Brain, so
	// every face agrees.
	//
	// Layout (Timothy, 2026-11-22): two rows, interim until the
	// dual-sided layout slice. Entries own the main row; the touch
	// keys and the `.*` switch own a controls row beneath it, so
	// the controls never crowd the entries off a narrow surface.
	import {
		getTosState,
		getConnectionState,
		getConnectionScope,
		sendCommand,
		sendTerminalCommand,
		sendTerminalKey,
		sendTerminalText,
		shellQuote,
		placementRelaunch,
		type TerminalKeyEvent
	} from '$lib/stores/ipc.svelte';

	const tosState = $derived(getTosState());
	const conn = $derived(getConnectionState());
	const scope = $derived(getConnectionScope());
	const activeSector = $derived(tosState.sectors[tosState.active_sector_index]);
	const activeHub = $derived(activeSector?.hubs[activeSector.active_hub_index]);
	const listing = $derived(activeHub?.shell_listing ?? null);
	const cwd = $derived(listing?.path ?? activeHub?.current_directory ?? '');
	const chipFilter = $derived(activeHub?.chip_filter ?? null);
	const showHidden = $derived(activeHub?.chips_show_hidden ?? false);

	// Placement (Spec §26.4): recent GUI launches with the machine
	// each ran on, from the Brain's registry. Shown unless the
	// prominence preference is `invisible`; each entry can be run
	// again in the other location.
	const prominence = $derived(
		tosState.settings?.global?.['tos.placement.prominence'] ?? 'glyph'
	);
	const launches = $derived(
		prominence === 'invisible' ? [] : (tosState.placement_launches ?? []).slice(-6)
	);

	// The entries actually shown: dotfiles out unless the panel's
	// switch says otherwise; while a fragment is being typed,
	// matches only — prefix matches first, then substring
	// matches. The listing arrives dirs-first and filtering
	// preserves that order inside each class.
	const visibleEntries = $derived.by(() => {
		if (!listing) return [];
		let entries = listing.entries;
		if (!showHidden) entries = entries.filter((e) => !e.name.startsWith('.'));
		const frag = chipFilter?.toLowerCase() ?? '';
		if (frag) {
			const prefix = entries.filter((e) => e.name.toLowerCase().startsWith(frag));
			const within = entries.filter(
				(e) => !e.name.toLowerCase().startsWith(frag) && e.name.toLowerCase().includes(frag)
			);
			entries = [...prefix, ...within];
		}
		return entries;
	});

	function toggleHidden() {
		sendCommand(`chips_set_show_hidden:${!showHidden}`);
	}

	// Breadcrumb segments for the current directory.
	const crumbs = $derived.by(() => {
		if (!cwd) return [] as { label: string; path: string }[];
		const out: { label: string; path: string }[] = [{ label: '/', path: '/' }];
		let acc = '';
		for (const part of cwd.split('/').filter(Boolean)) {
			acc += '/' + part;
			out.push({ label: part, path: acc });
		}
		return out;
	});

	function tapCrumb(path: string) {
		sendTerminalCommand(`cd ${shellQuote(path)}`);
	}
	function tapDir(name: string) {
		sendTerminalCommand(`cd ${shellQuote(name)}`);
	}
	function tapFile(name: string) {
		sendTerminalText(`${shellQuote(name)} `);
	}

	function sendFaceCommand(cmd: 'toggle-prompt' | 'show-prompt' | 'hide-prompt') {
		if (typeof window === 'undefined') return;
		const wk = (window as unknown as {
			webkit?: { messageHandlers?: { tosFace?: { postMessage: (m: string) => void } } };
		}).webkit;
		wk?.messageHandlers?.tosFace?.postMessage(cmd);
		window.dispatchEvent(new CustomEvent('tos:face-command', { detail: cmd }));
	}

	// Touch keys send raw key events; the Brain encodes them
	// against the terminal's mode (an arrow key does not have a
	// fixed byte sequence — it depends on cursor-key mode).
	const touchKeys: { id: string; label: string; title: string; ev: TerminalKeyEvent }[] = [
		{ id: 'tab', label: 'Tab', title: 'Send Tab completion', ev: { key: 'Tab', code: 'Tab' } },
		{ id: 'esc', label: 'Esc', title: 'Send Escape', ev: { key: 'Escape', code: 'Escape' } },
		{ id: 'up', label: '↑', title: 'Previous command', ev: { key: 'ArrowUp', code: 'ArrowUp' } },
		{ id: 'down', label: '↓', title: 'Next command', ev: { key: 'ArrowDown', code: 'ArrowDown' } },
		{ id: 'ctrlc', label: '^C', title: 'Interrupt (Ctrl+C)', ev: { key: 'c', code: 'KeyC', ctrl: true } },
		{ id: 'enter', label: '↵', title: 'Send Enter', ev: { key: 'Enter', code: 'Enter' } }
	];
</script>

<div class="accel-strip" data-testid="accel-chips">
	<div class="accel-row accel-row-main">
		<div class="accel-status" title="Brain connection">
			<span class="status-dot" class:online={conn === 'connected'}></span>
			<span class="status-label">{activeSector?.name ?? 'TOS'}</span>
			<!-- The connection-state badge: always renders the state
				word (LOCAL / REMOTE / CONNECTING / DISCONNECTED) so
				every surface state has one stable, testable home. -->
			<span class="status-scope" data-testid="connection-state-badge">{#if conn === 'connected'}<span data-testid="accel-scope">{scope === 'remote' ? 'REMOTE' : 'LOCAL'}</span>{:else if conn === 'connecting'}CONNECTING{:else}DISCONNECTED{/if}</span>
		</div>

		<button
			type="button"
			class="accel-chip prompt-toggle"
			data-testid="accel-prompt-toggle"
			aria-label="Toggle command prompt"
			title="Summon or dismiss prompt"
			onclick={() => sendFaceCommand('toggle-prompt')}>▸ CMD</button
		>

		{#if conn !== 'connected'}
			<span class="accel-note">{conn === 'connecting' ? 'CONNECTING…' : 'DISCONNECTED'}</span>
		{:else if listing}
			<nav class="accel-crumbs" aria-label="Current directory">
				{#each crumbs as crumb (crumb.path)}
					<button
						type="button"
						class="accel-chip crumb"
						data-testid="accel-crumb"
						onclick={() => tapCrumb(crumb.path)}>{crumb.label}</button
					>
				{/each}
			</nav>
			{#if chipFilter}
				<span class="accel-filter" data-testid="accel-filter">⌕ {chipFilter}</span>
			{/if}
			<div class="accel-entries">
				{#each visibleEntries as entry (entry.name)}
					{#if entry.is_dir}
						<button
							type="button"
							class="accel-chip dir"
							data-testid="accel-chip-dir"
							onclick={() => tapDir(entry.name)}>📁 {entry.name}</button
						>
					{:else}
						<button
							type="button"
							class="accel-chip file"
							data-testid="accel-chip-file"
							onclick={() => tapFile(entry.name)}>📄 {entry.name}</button
						>
					{/if}
				{/each}
				{#if chipFilter && visibleEntries.length === 0}
					<span class="accel-note" data-testid="accel-nomatch">no matches</span>
				{/if}
			</div>
		{:else}
			<span class="accel-note">{cwd}</span>
		{/if}
	</div>

	{#if conn === 'connected' && listing}
		{#if launches.length > 0}
		<div class="accel-row accel-row-launches" data-testid="accel-launches-row">
			{#each launches as launch (launch.id)}
				<span class="accel-chip launch-chip" data-testid="accel-launch">
					<span class="launch-glyph" data-testid="accel-launch-glyph"
						>{launch.placement === 'host' ? 'H' : 'S'}</span
					>
					<span class="launch-name">{launch.app}</span>
					<button
						type="button"
						class="launch-relaunch"
						data-testid="accel-launch-relaunch"
						title={launch.placement === 'host'
							? 'Run on the server instead'
							: 'Run here instead'}
						onclick={() => placementRelaunch(launch.id)}>⇄</button
					>
				</span>
			{/each}
		</div>
	{/if}

	<div class="accel-row accel-row-controls" data-testid="accel-controls-row">
			<div class="accel-keys" data-testid="accel-touch-keys" role="group" aria-label="Terminal keys">
				{#each touchKeys as key (key.id)}
					<button
						type="button"
						class="accel-chip key"
						data-testid={`accel-key-${key.id}`}
						title={key.title}
						onclick={() => sendTerminalKey(key.ev)}>{key.label}</button
					>
				{/each}
			</div>
			<button
				type="button"
				class="accel-chip toggle"
				class:on={showHidden}
				data-testid="accel-toggle-hidden"
				title="Show or hide dotfiles"
				onclick={toggleHidden}>.*</button
			>
		</div>
	{/if}
</div>

<style>
	.accel-strip {
		display: flex;
		flex-direction: column;
		justify-content: center;
		gap: 6px;
		height: 100%;
		padding: 6px 10px;
		user-select: none;
		-webkit-user-select: none;
	}
	.accel-row {
		display: flex;
		align-items: center;
		gap: 10px;
	}
	.accel-row-main {
		overflow-x: auto;
		overflow-y: hidden;
		white-space: nowrap;
		scrollbar-width: none;
		touch-action: pan-x;
		min-height: 44px;
	}
	.accel-row-main::-webkit-scrollbar {
		display: none;
	}
	.accel-row-controls {
		flex: none;
		gap: 8px;
	}
	.accel-row-launches {
		flex: none;
		gap: 8px;
		overflow-x: auto;
		scrollbar-width: none;
	}
	.accel-row-launches::-webkit-scrollbar {
		display: none;
	}
	.launch-chip {
		display: inline-flex;
		align-items: center;
		gap: 6px;
		min-height: 44px;
	}
	.launch-glyph {
		font-weight: 700;
		font-size: 11px;
		border: 1px solid currentColor;
		border-radius: 4px;
		padding: 1px 4px;
	}
	.launch-relaunch {
		min-width: 44px;
		min-height: 44px;
		border: none;
		background: transparent;
		color: inherit;
		font-size: 15px;
		cursor: pointer;
	}
	.accel-status {
		display: flex;
		align-items: center;
		gap: 6px;
		flex: none;
		font-size: 11px;
		letter-spacing: 0.08em;
		color: var(--color-text, #e0f7fa);
	}
	.status-dot {
		width: 8px;
		height: 8px;
		border-radius: 50%;
		background: #ff5252;
	}
	.status-scope {
		font-size: 10px;
		letter-spacing: 0.08em;
		opacity: 0.75;
	}
	.status-dot.online {
		background: #69f0ae;
	}
	.accel-keys,
	.accel-crumbs,
	.accel-entries {
		display: flex;
		align-items: center;
		gap: 8px;
	}
	.accel-chip {
		flex: none;
		display: inline-flex;
		align-items: center;
		justify-content: center;
		min-height: 44px;
		min-width: 44px;
		padding: 8px 14px;
		border-radius: 999px;
		border: 1px solid rgba(0, 229, 255, 0.35);
		background: rgba(10, 25, 35, 0.72);
		color: var(--color-text, #e0f7fa);
		font-size: 13px;
		cursor: pointer;
		/* No backdrop-filter and no transform on chips: both create
		   composited layers, and on device the chips surface paints
		   stale ghost rectangles on tap in the face's web view.
		   This build tests whether they are the trigger — the
		   press feedback below is colour-only, which repaints
		   without a layer. */
		touch-action: manipulation;
		-webkit-tap-highlight-color: transparent;
		transition: border-color 120ms ease, background-color 120ms ease;
	}
	.accel-chip:hover {
		border-color: var(--color-primary, #00e5ff);
	}
	.accel-chip:active {
		background: rgba(0, 229, 255, 0.22);
		border-color: var(--color-primary, #00e5ff);
	}
	.accel-chip.prompt-toggle {
		border-color: var(--color-primary, #00e5ff);
		color: var(--color-primary, #00e5ff);
		font-weight: 700;
		letter-spacing: 0.06em;
	}
	.accel-chip.key {
		font-family: var(--font-mono, monospace);
		padding: 8px 12px;
	}
	.accel-chip.crumb {
		border-style: dashed;
		opacity: 0.85;
	}
	.accel-chip.toggle {
		font-family: var(--font-mono, monospace);
		padding: 8px 12px;
		opacity: 0.75;
	}
	.accel-chip.toggle.on {
		opacity: 1;
		border-color: var(--color-primary, #00e5ff);
		color: var(--color-primary, #00e5ff);
	}
	.accel-filter {
		flex: none;
		font-size: 12px;
		letter-spacing: 0.04em;
		color: var(--color-primary, #00e5ff);
		opacity: 0.9;
	}
	.accel-chip.dir {
		color: var(--color-primary, #00e5ff);
	}
	.accel-note {
		font-size: 12px;
		letter-spacing: 0.08em;
		opacity: 0.7;
		color: var(--color-text, #e0f7fa);
	}
</style>
