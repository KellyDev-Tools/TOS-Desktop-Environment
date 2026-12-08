<script lang="ts">
	// Phase 1.6 — the prompt surface's input. It acts independently:
	// it is not docked to the terminal view and does not depend on
	// it. Submitting types the command into the terminal (the same
	// bytes as typing it there), so the terminal stays a normal
	// terminal. SEARCH / AI modes are shown but inert — their
	// information providers are frozen by the scope split.
	//
	// Placement (Spec §26.4): a submission naming a GUI app is a
	// launch, not a terminal command. The bar asks the Brain's
	// placement router first; only a SESSION answer falls through
	// to typing into the terminal, unchanged.
	import { sendTerminalCommand, promptLaunch, getConnectionState } from '$lib/stores/ipc.svelte';

	let value = $state('');
	let inputEl: HTMLInputElement | null = $state(null);
	// Loud refusal: a command submitted while the Brain link is
	// down must never vanish silently. The refusal is shown, and
	// the command stays in the prompt so it can be resent when
	// the link returns — input is refused, never dropped.
	let refused = $state(false);

	const conn = $derived(getConnectionState());

	$effect(() => {
		inputEl?.focus();
	});

	$effect(() => {
		if (conn === 'connected') refused = false;
	});

	function notifyHidePrompt() {
		if (typeof window === 'undefined') return;
		const wk = (window as unknown as {
			webkit?: { messageHandlers?: { tosFace?: { postMessage: (m: string) => void } } };
		}).webkit;
		wk?.messageHandlers?.tosFace?.postMessage('hide-prompt');
		window.dispatchEvent(new CustomEvent('tos:face-command', { detail: 'hide-prompt' }));
	}

	async function submit() {
		const cmd = value.trim();
		if (!cmd) return;
		if (getConnectionState() === 'disconnected') {
			// Refuse loudly and keep the command in the prompt.
			refused = true;
			return;
		}
		value = '';
		const verdict = await promptLaunch(cmd);
		if (!verdict || verdict === 'SESSION') {
			// While connecting, the command queues for the socket
			// (type-ahead). If it still never lands, surface the same
			// refusal and put the command back rather than dropping it.
			void sendTerminalCommand(cmd).then((res) => {
				if (res === null) {
					refused = true;
					if (!value) value = cmd;
				}
			});
		}
	}

	function dismiss() {
		value = '';
		inputEl?.blur();
		notifyHidePrompt();
	}

	function onKeydown(e: KeyboardEvent) {
		if (e.key === 'Enter') {
			submit();
		} else if (e.key === 'Escape') {
			dismiss();
		}
	}
</script>

<div class="prompt-input-bar glass-panel" data-testid="prompt-input-bar">
	<div class="prompt-modes" role="tablist" aria-label="Prompt mode">
		<button type="button" class="mode-pill active" role="tab" aria-selected="true">CMD</button>
		<button
			type="button"
			class="mode-pill"
			role="tab"
			aria-selected="false"
			disabled
			title="Search provider is frozen (scope split)">SEARCH</button
		>
		<button
			type="button"
			class="mode-pill"
			role="tab"
			aria-selected="false"
			disabled
			title="AI provider is frozen (scope split)">AI</button
		>
	</div>
	<input
		bind:this={inputEl}
		bind:value
		class="prompt-input"
		data-testid="prompt-input"
		type="text"
		placeholder="Type a command — Enter or Run executes it in the terminal"
		autocomplete="off"
		spellcheck="false"
		onkeydown={onKeydown}
	/>
	<button
		type="button"
		class="prompt-action run"
		data-testid="prompt-submit"
		aria-label="Run command"
		title="Run command"
		onclick={submit}>↵</button
	>
	<button
		type="button"
		class="prompt-action dismiss"
		data-testid="prompt-dismiss"
		aria-label="Dismiss prompt"
		title="Dismiss prompt"
		onclick={dismiss}>✕</button
	>
</div>

{#if refused}
	<div class="prompt-refusal" data-testid="loud-refusal-banner" role="alert">
		Brain offline — command not sent. It is still in the prompt; send it again when the
		link returns.
	</div>
{/if}

<style>
	.prompt-input-bar {
		display: flex;
		align-items: center;
		gap: 10px;
		margin: 12px;
		padding: 10px 14px;
		border-radius: 14px;
	}
	.prompt-modes {
		display: flex;
		gap: 6px;
		flex: none;
	}
	.mode-pill {
		min-height: 44px;
		min-width: 44px;
		padding: 8px 14px;
		border-radius: 999px;
		border: 1px solid rgba(0, 229, 255, 0.35);
		background: transparent;
		color: var(--color-text, #e0f7fa);
		font-size: 12px;
		letter-spacing: 0.1em;
		cursor: pointer;
		touch-action: manipulation;
	}
	.mode-pill.active {
		background: var(--color-primary, #00e5ff);
		color: #06222b;
		font-weight: 700;
	}
	.mode-pill:disabled {
		opacity: 0.35;
		cursor: not-allowed;
	}
	.prompt-input {
		flex: 1;
		min-width: 0;
		min-height: 44px;
		background: rgba(0, 0, 0, 0.25);
		border: 1px solid rgba(0, 229, 255, 0.25);
		border-radius: 10px;
		padding: 10px 12px;
		color: var(--color-text, #e0f7fa);
		font-size: 15px;
		outline: none;
	}
	.prompt-input:focus {
		border-color: var(--color-primary, #00e5ff);
	}
	.prompt-action {
		flex: none;
		display: inline-flex;
		align-items: center;
		justify-content: center;
		min-width: 44px;
		min-height: 44px;
		padding: 8px 14px;
		border-radius: 10px;
		border: 1px solid rgba(0, 229, 255, 0.4);
		background: rgba(10, 25, 35, 0.78);
		color: var(--color-text, #e0f7fa);
		font-size: 16px;
		font-weight: 700;
		cursor: pointer;
		touch-action: manipulation;
		-webkit-tap-highlight-color: transparent;
		transition: transform 80ms ease, background-color 120ms ease;
	}
	.prompt-action.run {
		background: var(--color-primary, #00e5ff);
		color: #06222b;
		border-color: var(--color-primary, #00e5ff);
	}
	.prompt-action:active {
		transform: scale(0.95);
	}
	.prompt-refusal {
		margin: 0 12px 12px;
		padding: 10px 14px;
		border-radius: 10px;
		border: 1px solid var(--color-warning, #ffb74d);
		background: rgba(60, 35, 5, 0.85);
		color: var(--color-warning, #ffb74d);
		font-size: 14px;
		font-weight: 600;
	}
</style>
