<script lang="ts">
	import { onDestroy } from 'svelte';
	import { createSessionWork } from '$lib/session-scope';
	const work = createSessionWork();
	onDestroy(() => work.dispose());
	import { page } from '$app/stores';
	import { goto } from '$app/navigation';
	import Logo from '$lib/components/Logo.svelte';
	import { user, signInWithGoogle, signInWithApple, signInWithMagicLink } from '$lib/stores/auth';
	import { safeNext } from '$lib/next-destination';

	// Where to return after signing in; anything unsafe falls back to home.
	const next = $derived(safeNext($page.url.searchParams.get('next')));

	let email = $state('');
	let loading = $state(false);
	let errorMessage = $state('');
	let successMessage = $state('');

	// Check for error in URL
	$effect(() => {
		const error = $page.url.searchParams.get('error');
		if (error) {
			errorMessage = error;
		}
	});

	// Redirect if already logged in
	$effect(() => {
		if ($user) {
			goto(next);
		}
	});

	async function handleGoogleSignIn() {
		const isCurrent = work.capture();
		loading = true;
		errorMessage = '';
		try {
			await signInWithGoogle(next);
		} catch (err) {
			if (isCurrent()) errorMessage = err instanceof Error ? err.message : 'Failed to sign in with Google';
		} finally {
			if (isCurrent()) loading = false;
		}
	}

	async function handleAppleSignIn() {
		const isCurrent = work.capture();
		loading = true;
		errorMessage = '';
		try {
			await signInWithApple(next);
		} catch (err) {
			if (isCurrent()) errorMessage = err instanceof Error ? err.message : 'Failed to sign in with Apple';
		} finally {
			if (isCurrent()) loading = false;
		}
	}

	async function handleMagicLink() {
		if (!email) {
			errorMessage = 'Please enter your email';
			return;
		}

		const isCurrent = work.capture();
		loading = true;
		errorMessage = '';
		try {
			await signInWithMagicLink(email, next);
			if (isCurrent()) successMessage = 'Check your email for a sign-in link!';
		} catch (err) {
			if (isCurrent()) errorMessage = err instanceof Error ? err.message : 'Failed to send magic link';
		} finally {
			if (isCurrent()) loading = false;
		}
	}
</script>

<div class="auth-container">
	<div class="auth-card">
		<div class="mark"><Logo size={48} wordmark={false} /></div>
		<h1>Meetful</h1>
		<p class="subtitle">Find the perfect meeting time for everyone</p>

		{#if errorMessage}
			<div class="error">{errorMessage}</div>
		{/if}

		{#if successMessage}
			<div class="success">{successMessage}</div>
		{/if}

		<div class="oauth-buttons">
			<button class="oauth-button google" onclick={handleGoogleSignIn} disabled={loading}>
				Continue with Google
			</button>
			<button class="oauth-button apple" onclick={handleAppleSignIn} disabled={loading}>
				Continue with Apple
			</button>
		</div>

		<div class="divider">
			<span>or</span>
		</div>

		<form onsubmit={(e) => { e.preventDefault(); handleMagicLink(); }}>
			<input
				type="email"
				bind:value={email}
				placeholder="Enter your email"
				disabled={loading}
			/>
			<button type="submit" class="btn primary" disabled={loading}>
				{loading ? 'Sending...' : 'Send Magic Link'}
			</button>
		</form>
	</div>
</div>

<style>
	.auth-container {
		display: flex;
		justify-content: center;
		align-items: center;
		min-height: 100vh;
		padding: 1rem;
		box-sizing: border-box;
	}

	.auth-card {
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
		padding: 2rem;
		width: 100%;
		max-width: 400px;
		box-sizing: border-box;
		box-shadow: var(--mf-shadow);
	}

	.mark {
		display: flex;
		justify-content: center;
		margin-bottom: 0.75rem;
	}

	h1 {
		margin: 0 0 0.5rem;
		text-align: center;
		font-size: 1.75rem;
	}

	.subtitle {
		margin: 0 0 1.5rem;
		text-align: center;
		color: var(--mf-muted);
	}

	.error {
		background: var(--mf-danger-bg);
		color: var(--mf-danger);
		padding: 0.75rem;
		border-radius: var(--mf-radius-field);
		margin-bottom: 1rem;
		font-size: 0.875rem;
	}

	.success {
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
		padding: 0.75rem;
		border-radius: var(--mf-radius-field);
		margin-bottom: 1rem;
		font-size: 0.875rem;
	}

	.oauth-buttons {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	.oauth-button {
		display: flex;
		align-items: center;
		justify-content: center;
		gap: 0.5rem;
		min-height: 48px;
		padding: 0.75rem 1rem;
		border: 1px solid #747775;
		border-radius: var(--mf-radius-button);
		font-size: 1rem;
		font-weight: 600;
		cursor: pointer;
		transition: background 0.2s;
	}

	/* Google and Apple set their own button colors, in light and dark. */
	.oauth-button.google:hover:not(:disabled) {
		background: #f2f2f2;
	}

	.oauth-button:disabled {
		opacity: 0.6;
		cursor: not-allowed;
	}

	.oauth-button.google {
		background: #ffffff;
		color: #1f1f1f;
	}

	@media (prefers-color-scheme: dark) {
		.oauth-button.google {
			background: #131314;
			border-color: #8e918f;
			color: #e3e3e3;
		}

		.oauth-button.google:hover:not(:disabled) {
			background: #1f1f20;
		}
	}

	.oauth-button.apple {
		background: black;
		color: white;
		border-color: black;
	}

	.oauth-button.apple:hover:not(:disabled) {
		background: #333;
	}

	.divider {
		display: flex;
		align-items: center;
		margin: 1.5rem 0;
	}

	.divider::before,
	.divider::after {
		content: '';
		flex: 1;
		height: 1px;
		background: var(--mf-line);
	}

	.divider span {
		padding: 0 1rem;
		color: var(--mf-muted);
		font-size: 0.875rem;
	}

	form {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

</style>
