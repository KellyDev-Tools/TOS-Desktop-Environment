<script lang="ts">
	import {
		connect,
		getActiveWsUrl,
		getAuthError,
		hasInjectedAuthToken,
		needsConnectionSetup,
		setAuthToken
	} from '$lib/stores/ipc.svelte';

	// Connection setup, presented in-face whenever the face
	// starts unconfigured (no saved host) or auth was refused.
	// No env vars, no doc-hunting: host + token here, persisted
	// to localStorage, connect. When the local shell injected a
	// token-file token, the token field is not demanded — the
	// co-located face already authenticates automatically.
	const authError = $derived(getAuthError());
	const unconfigured = $derived(needsConnectionSetup());
	const injected = hasInjectedAuthToken();

	let hostInput = $state('127.0.0.1');
	let portInput = $state('7001');
	let tokenInput = $state('');

	// Prefill from the current target when one exists.
	$effect(() => {
		const current = getActiveWsUrl();
		if (current) {
			try {
				const url = new URL(current);
				hostInput = url.hostname;
				portInput = url.port || '7001';
			} catch {
				// keep defaults
			}
		}
	});

	function handleConnect() {
		if (!hostInput || !portInput) return;
		if (!injected) setAuthToken(tokenInput);
		connect(`wss://${hostInput}:${portInput}`);
	}
</script>

<div class="connection-setup" data-testid="connection-setup">
	<div class="setup-title">
		{unconfigured ? 'CONNECT TO A BRAIN' : 'CONNECTION SETUP'}
	</div>
	{#if authError}
		<div class="setup-error" data-testid="connection-setup-error" role="alert">
			{authError}
		</div>
	{/if}
	<div class="input-group">
		<label for="setup-host">Host</label>
		<input
			id="setup-host"
			data-testid="setup-host"
			type="text"
			bind:value={hostInput}
			placeholder="127.0.0.1 or tailnet name"
			autocomplete="off"
			spellcheck="false"
		/>
	</div>
	<div class="input-group">
		<label for="setup-port">Port</label>
		<input
			id="setup-port"
			data-testid="setup-port"
			type="text"
			bind:value={portInput}
			placeholder="7001"
			autocomplete="off"
			spellcheck="false"
		/>
	</div>
	{#if injected}
		<div class="setup-note">
			Auth token supplied by the local token file — nothing to enter.
		</div>
	{:else}
		<div class="input-group">
			<label for="setup-token">Auth token</label>
			<input
				id="setup-token"
				data-testid="setup-token"
				type="password"
				bind:value={tokenInput}
				placeholder="only if the Brain requires one"
				autocomplete="off"
				spellcheck="false"
			/>
		</div>
	{/if}
	<button
		class="connect-btn"
		data-testid="setup-connect"
		onclick={handleConnect}
	>
		CONNECT
	</button>
</div>

<style>
	.connection-setup {
		display: flex;
		flex-direction: column;
		gap: var(--space-md);
		width: 100%;
		text-align: left;
	}

	.setup-title {
		font-family: var(--font-display);
		font-size: 1rem;
		font-weight: 700;
		letter-spacing: 0.15em;
		color: var(--color-accent);
		text-align: center;
	}

	.setup-error {
		background: rgba(120, 20, 20, 0.45);
		border: 1px solid rgba(255, 120, 120, 0.5);
		border-radius: var(--radius-sm);
		color: #ffcdd2;
		font-size: 0.85rem;
		line-height: 1.5;
		padding: 0.6rem;
	}

	.setup-note {
		font-size: 0.8rem;
		color: var(--color-text-dim);
		line-height: 1.5;
	}

	.input-group {
		display: flex;
		flex-direction: column;
		gap: 6px;
	}

	.input-group label {
		font-size: 0.75rem;
		color: var(--color-text-muted);
		text-transform: uppercase;
		letter-spacing: 1px;
	}

	.input-group input {
		background: rgba(0, 0, 0, 0.4);
		border: 1px solid var(--color-border);
		color: var(--color-text);
		padding: 0.6rem;
		min-height: 44px;
		box-sizing: border-box;
		border-radius: var(--radius-sm);
		font-family: var(--font-mono);
		transition: border-color 0.2s ease;
		font-size: 0.9rem;
	}

	.input-group input:focus {
		outline: none;
		border-color: var(--color-accent);
	}

	.connect-btn {
		background: var(--color-accent);
		color: var(--color-bg);
		border: none;
		padding: 0.75rem;
		min-height: 44px;
		border-radius: var(--radius-sm);
		font-weight: bold;
		font-family: var(--font-display);
		letter-spacing: 1px;
		cursor: pointer;
		transition: opacity 0.2s ease, transform 0.1s ease;
		margin-top: var(--space-sm);
	}

	.connect-btn:hover {
		opacity: 0.9;
	}

	.connect-btn:active {
		transform: scale(0.98);
	}
</style>
