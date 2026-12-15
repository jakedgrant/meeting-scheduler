<script lang="ts">
	import { goto } from '$app/navigation';
	import { user } from '$lib/stores/auth';
	import { joinPath } from '$lib/join-by-code';
	import Logo from '$lib/components/Logo.svelte';
	import TallyBar from '$lib/components/TallyBar.svelte';

	$effect(() => {
		if ($user) {
			goto('/polls');
		}
	});

	const groups = ['Book clubs', 'Bible studies', 'Game nights', 'Supper clubs', 'Hobby groups', 'Family get-togethers'];
	const steps = [
		{ title: 'Pick a few dates', text: 'Add the days and times that could work. Evenings, weekends, or all day.' },
		{ title: 'Send one link', text: 'Drop it in the group chat. Everyone taps yes, maybe or no for each date.' },
		{ title: 'See the day that works', text: "The best day rises to the top. Pick it, and everyone can add it to their calendar." }
	];
	// A sample poll for the hero: nine people, counted the way real results are.
	const sample = [
		{ when: 'Thu, Jan 15 · 7 PM', summary: { available: 7, maybe: 1, unavailable: 0, noResponse: 1 }, best: true },
		{ when: 'Tue, Jan 20 · 7 PM', summary: { available: 4, maybe: 2, unavailable: 2, noResponse: 1 }, best: false },
		{ when: 'Sat, Jan 24 · 10 AM', summary: { available: 3, maybe: 1, unavailable: 4, noResponse: 1 }, best: false }
	];

	let joinDialog: HTMLDialogElement | undefined = $state();
	let code = $state('');
	let codeError = $state('');

	function joinWithCode(event: SubmitEvent) {
		event.preventDefault();
		const trimmed = code.trim().toUpperCase();
		if (trimmed.length !== 6) {
			codeError = 'Codes are 6 letters and numbers.';
			return;
		}
		goto(joinPath(trimmed));
	}
</script>

<div class="landing">
	<header class="wrap">
		<a href="/" class="home"><Logo /></a>
		<nav aria-label="Main">
			<a href="#how" class="nav-link">How it works</a>
			<a href="/auth" class="nav-link sign-in">Sign in</a>
			<a href="/auth" class="btn primary">Start a poll</a>
		</nav>
	</header>

	<main>
		<section class="wrap hero">
			<div class="pitch">
				<h1>Find a day that works for everyone.</h1>
				<p class="lead">
					For book clubs, Bible studies, game nights and friend groups. Pick a few dates, send one link,
					and see which day the most people can make.
				</p>
				<div class="cta">
					<a href="/auth" class="btn primary">Start a poll</a>
					<button type="button" class="btn secondary" onclick={() => joinDialog?.showModal()}>Join with a code</button>
				</div>
				<p class="small">Friends answer with just their name. No account needed to vote.</p>
			</div>

			<figure class="sample" aria-label="A sample poll: Thursday, January 15 is the day most people can make">
				<div class="sample-head">
					<h2>Book club, January</h2>
					<span>8 of 9 answered</span>
				</div>
				{#each sample as row (row.when)}
					<div class="sample-row" class:best={row.best}>
						<div class="sample-line">
							<span class="when">{row.when}</span>
							{#if row.best}<span class="most">Best day</span>{/if}
						</div>
						<TallyBar summary={row.summary} />
					</div>
				{/each}
				<figcaption>
					<span>Blue: yes</span><span>Orange: maybe</span><span>Gray: no</span><span>Dashed: no answer</span>
				</figcaption>
			</figure>
		</section>

		<section class="made-for" aria-label="Made for">
			<div class="wrap chips">
				<span class="made-for-label">Made for</span>
				{#each groups as group (group)}
					<span class="group">{group}</span>
				{/each}
			</div>
		</section>

		<section id="how" class="wrap how">
			<h2>Three steps, no group text chaos</h2>
			<ol class="steps">
				{#each steps as step, index (step.title)}
					<li class="card step">
						<span class="number" class:last={index === steps.length - 1} aria-hidden="true">{index + 1}</span>
						<h3>{step.title}</h3>
						<p>{step.text}</p>
					</li>
				{/each}
			</ol>
			<div class="extras">
				<p><strong>Spot clashes first.</strong> Connect Google Calendar and Meetful flags dates when you're already busy. It sees busy or free, never your events.</p>
				<p><strong>Everywhere your group is.</strong> On iPhone, Android and the web, all in sync.</p>
			</div>
		</section>
	</main>

	<footer>
		<div class="wrap footer-row">
			<span>&copy; 2026 Meetful</span>
			<span class="footer-links"><a href="/about">About</a><a href="/privacy">Privacy</a></span>
		</div>
	</footer>

	<dialog bind:this={joinDialog} aria-labelledby="join-title" onclose={() => { codeError = ''; }}>
		<form onsubmit={joinWithCode}>
			<h2 id="join-title">Join with a code</h2>
			<label for="join-code">The 6-character code from your host</label>
			<input id="join-code" bind:value={code} maxlength="6" autocomplete="off" autocapitalize="characters"
				spellcheck="false" aria-invalid={codeError ? 'true' : undefined} aria-describedby={codeError ? 'join-error' : undefined} />
			{#if codeError}<p id="join-error" class="error" role="alert">{codeError}</p>{/if}
			<div class="dialog-actions">
				<button type="button" class="btn quiet" onclick={() => joinDialog?.close()}>Cancel</button>
				<button type="submit" class="btn primary">See the poll</button>
			</div>
		</form>
	</dialog>
</div>

<style>
	.landing {
		min-height: 100vh;
		display: flex;
		flex-direction: column;
	}

	.wrap {
		box-sizing: border-box;
		width: 100%;
		max-width: 1120px;
		margin: 0 auto;
		padding-inline: 24px;
	}

	header {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 16px;
		padding-block: 20px;
	}

	.home {
		color: inherit;
		text-decoration: none;
	}

	nav {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 8px;
	}

	.nav-link {
		padding: 12px 14px;
		color: var(--mf-ink);
		font-weight: 500;
		text-decoration: none;
	}

	.nav-link.sign-in {
		color: var(--mf-pine);
		font-weight: 600;
	}

	main {
		flex: 1;
	}

	.hero {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 56px;
		padding-block: 48px 72px;
	}

	.pitch {
		flex: 1 1 420px;
		display: flex;
		flex-direction: column;
		gap: 22px;
	}

	h1 {
		margin: 0;
		font-size: clamp(2.25rem, 5vw, 3.5rem);
		line-height: 1.05;
		letter-spacing: -0.025em;
	}

	.lead {
		max-width: 520px;
		margin: 0;
		font-size: 1.1875rem;
		line-height: 1.55;
		color: var(--mf-muted);
	}

	.cta {
		display: flex;
		flex-wrap: wrap;
		gap: 12px;
	}

	.cta .btn {
		min-height: 52px;
		padding: 0 24px;
		font-size: 1.0625rem;
	}

	.small {
		margin: 0;
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.sample {
		flex: 1 1 380px;
		box-sizing: border-box;
		max-width: 420px;
		margin: 0 auto;
		display: flex;
		flex-direction: column;
		gap: 14px;
		padding: 22px;
		border: 1px solid var(--mf-line);
		border-radius: 20px;
		background: var(--mf-card);
		box-shadow: 0 18px 40px rgb(28 35 33 / 0.08);
	}

	.sample-head {
		display: flex;
		align-items: baseline;
		justify-content: space-between;
		gap: 8px;
	}

	.sample-head h2 {
		margin: 0;
		font-size: 1.25rem;
	}

	.sample-head span,
	figcaption {
		font-size: 0.8125rem;
		color: var(--mf-muted);
	}

	.sample-row {
		display: flex;
		flex-direction: column;
		gap: 8px;
		padding: 12px 14px;
		border: 1px solid var(--mf-line);
		border-radius: 14px;
	}

	.sample-row.best {
		border: 2px solid var(--mf-marigold);
		background: var(--mf-warn-bg);
	}

	.sample-line {
		display: flex;
		justify-content: space-between;
		gap: 8px;
	}

	.when {
		font-weight: 600;
	}

	.most {
		font-size: 0.8125rem;
		font-weight: 600;
	}

	figcaption {
		display: flex;
		flex-wrap: wrap;
		gap: 14px;
		font-size: 0.75rem;
	}

	.made-for {
		border-block: 1px solid var(--mf-line);
		background: var(--mf-card);
	}

	.chips {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: center;
		gap: 10px;
		padding-block: 28px;
	}

	.made-for-label {
		margin-right: 6px;
		font-size: 0.9375rem;
		color: var(--mf-muted);
	}

	.group {
		padding: 8px 14px;
		border-radius: 999px;
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
		font-size: 0.875rem;
		font-weight: 600;
	}

	.how {
		display: flex;
		flex-direction: column;
		gap: 32px;
		padding-block: 72px;
	}

	.how h2 {
		margin: 0;
		font-size: clamp(1.75rem, 4vw, 2.125rem);
		letter-spacing: -0.015em;
	}

	.steps {
		display: grid;
		grid-template-columns: repeat(auto-fit, minmax(260px, 1fr));
		gap: 20px;
		margin: 0;
		padding: 0;
		list-style: none;
	}

	.step {
		display: flex;
		flex-direction: column;
		gap: 10px;
		padding: 24px;
	}

	.number {
		display: flex;
		align-items: center;
		justify-content: center;
		width: 40px;
		height: 40px;
		border-radius: 12px;
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
		font-weight: 700;
	}

	.number.last {
		background: var(--mf-warn-bg);
		color: var(--mf-ink);
	}

	.step h3 {
		margin: 0;
		font-size: 1.3125rem;
	}

	.step p,
	.extras p {
		margin: 0;
		line-height: 1.5;
		color: var(--mf-muted);
	}

	.extras {
		display: flex;
		flex-wrap: wrap;
		gap: 20px;
	}

	.extras p {
		flex: 1 1 300px;
		font-size: 0.9375rem;
	}

	.extras strong {
		color: var(--mf-ink);
	}

	footer {
		border-top: 1px solid var(--mf-line);
	}

	.footer-row {
		display: flex;
		flex-wrap: wrap;
		justify-content: space-between;
		gap: 16px;
		padding-block: 24px;
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.footer-links {
		display: flex;
		gap: 16px;
	}

	dialog {
		width: min(24rem, calc(100vw - 2rem));
		padding: 1.25rem;
	}

	dialog form {
		display: flex;
		flex-direction: column;
		gap: 10px;
	}

	dialog h2 {
		margin: 0;
		font-size: 1.25rem;
	}

	dialog label {
		font-size: 0.875rem;
		font-weight: 600;
	}

	#join-code {
		font: 700 1.5rem var(--mf-font-display);
		letter-spacing: 0.14em;
		text-transform: uppercase;
	}

	.error {
		margin: 0;
		font-size: 0.875rem;
		color: var(--mf-danger);
	}

	.dialog-actions {
		display: flex;
		justify-content: flex-end;
		gap: 8px;
	}
</style>
