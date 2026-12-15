<script lang="ts">
	import { goto } from '$app/navigation';
	import { user } from '$lib/stores/auth';
	import Logo from '$lib/components/Logo.svelte';

	$effect(() => {
		if ($user) {
			goto('/polls');
		}
	});
</script>

<div class="landing">
	<header>
		<Logo />
		<nav>
			<a href="/auth">Sign In</a>
		</nav>
	</header>

	<main>
		<h1>Find the perfect meeting time</h1>
		<p class="tagline">
			Create polls, share with your team, and find when everyone is available.
		</p>
		<div class="cta-buttons">
			<a href="/auth" class="btn primary">Get Started Free</a>
		</div>

		<div class="features">
			<div class="feature">
				<h3>Easy Scheduling</h3>
				<p>Create a poll in seconds. Add time options and share with participants.</p>
			</div>
			<div class="feature">
				<h3>Real-time Updates</h3>
				<p>See responses as they come in. Find the best time instantly.</p>
			</div>
			<div class="feature">
				<h3>Works Everywhere</h3>
				<p>Available on iOS, Android, and Web. Your polls sync across all devices.</p>
			</div>
		</div>
	</main>

	<footer>
		<p>&copy; 2026 Meetful · <a href="/about">About</a> · <a href="/privacy">Privacy</a></p>
	</footer>
</div>

<style>
	.landing {
		min-height: 100vh;
		display: flex;
		flex-direction: column;
	}

	header {
		display: flex;
		justify-content: space-between;
		align-items: center;
		padding: 1rem 2rem;
		border-bottom: 1px solid var(--mf-line);
	}

	nav a {
		font-weight: 600;
		text-decoration: none;
	}

	nav a:hover {
		text-decoration: underline;
	}

	main {
		flex: 1;
		max-width: 800px;
		margin: 0 auto;
		padding: 4rem 2rem;
		text-align: center;
	}

	h1 {
		font-size: clamp(2rem, 6vw, 2.75rem);
		margin: 0 0 1rem;
	}

	.tagline {
		font-size: 1.25rem;
		color: var(--mf-muted);
		margin: 0 0 2rem;
	}

	.cta-buttons {
		margin-bottom: 4rem;
	}

	.btn {
		min-height: 52px;
		padding: 0 2rem;
		font-size: 1.125rem;
	}

	.features {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
		gap: 2rem;
		text-align: left;
	}

	.feature {
		padding: 1.5rem;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
	}

	.feature h3 {
		margin: 0 0 0.5rem;
		font-size: 1.25rem;
	}

	.feature p {
		margin: 0;
		color: var(--mf-muted);
	}

	footer {
		padding: 2rem;
		text-align: center;
		border-top: 1px solid var(--mf-line);
		color: var(--mf-muted);
	}

	footer a {
		color: inherit;
	}
</style>
