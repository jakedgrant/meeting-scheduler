<script lang="ts">
	import { onMount, onDestroy } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/stores';
	import { signInHref } from '$lib/next-destination';
	import { user, profile, signOut } from '$lib/stores/auth';
	import {
		createdPolls, joinedPolls, pollsLoading, pollsLoadError, pollSummaries, pollListSections,
		loadMyPolls, loadMorePolls, loadPollByCode, joinPoll
	} from '$lib/stores/polls';
	import { joinByCode } from '$lib/join-by-code';
	import Logo from '$lib/components/Logo.svelte';

	import { createSessionWork } from '$lib/session-scope';
	const work = createSessionWork();
	onDestroy(() => work.dispose());

	let joinCode = $state('');
	let joinError = $state('');
	let joinLoading = $state(false);

	$effect(() => {
		if ($user === null) {
			goto(signInHref($page.url));
		}
	});

	onMount(() => {
		let account: string | null | undefined;
		let timer: ReturnType<typeof setTimeout> | undefined;
		const stop = user.subscribe(value => {
			const next = value?.id ?? null;
			if (account === next) return;
			account = next;
			work.invalidate();
			if (timer) clearTimeout(timer);
			joinCode = ''; joinError = ''; joinLoading = false;
			if (!next) return;
			const isCurrent = work.capture();
			timer = setTimeout(() => {
				if (isCurrent()) void loadMyPolls();
			}, 0);
		});
		return () => { if (timer) clearTimeout(timer); stop(); };
	});

	async function handleSignOut() {
		if (await signOut()) goto('/');
	}

	async function handleJoinByCode() {
		const code = joinCode.trim().toUpperCase();

		if (!code) {
			joinError = 'Please enter a code';
			return;
		}

		if (code.length !== 6) {
			joinError = 'Code must be 6 characters';
			return;
		}

		const isCurrent = work.capture();
		joinError = '';
		joinLoading = true;

		try {
			const outcome = await joinByCode(code, { loadPollByCode, joinPoll });
			if (!isCurrent()) return;

			if (!outcome.ok) {
				joinError = outcome.message;
				return;
			}

			// Joining is what lets this account open the poll.
			goto(`/polls/${outcome.pollId}`);
		} catch (err) {
			console.error('Failed to join poll');
			if (isCurrent()) joinError = 'Failed to join poll. Please try again.';
		} finally {
			if (isCurrent()) joinLoading = false;
		}
	}


	function formatDate(dateString: string): string {
		return new Date(dateString).toLocaleDateString();
	}

	function formatTimeRange(pollId: string): string {
		const summary = $pollSummaries[pollId];
		if (!summary?.earliest_start || !summary.latest_start) return 'No time options';
		const range = { earliest: new Date(summary.earliest_start), latest: new Date(summary.latest_start) };

		const formatTime = (date: Date) => {
			return date.toLocaleString('en-US', {
				month: 'short',
				day: 'numeric',
				hour: 'numeric',
				minute: '2-digit',
				hour12: true
			});
		};

		return `${formatTime(range.earliest)} - ${formatTime(range.latest)}`;
	}

	function participantLabel(pollId: string): string {
		const count = $pollSummaries[pollId]?.participant_count ?? 0;
		return `${count} participant${count !== 1 ? 's' : ''}`;
	}

	function getStatusBadgeClass(status: string): string {
		switch (status) {
			case 'active':
				return 'badge-active';
			case 'closed':
				return 'badge-closed';
			case 'archived':
				return 'badge-archived';
			default:
				return 'badge-draft';
		}
	}
</script>

{#snippet loadMore(role: 'owner' | 'member', shown: number)}
	{@const section = $pollListSections[role]}
	{#if section.nextCursor}
		<div class="load-more">
			<span>Showing {shown} of {section.total}</span>
			<button type="button" class="btn" disabled={section.loadingMore} onclick={() => loadMorePolls(role)}>
				{section.loadingMore ? 'Loading...' : 'Load more'}
			</button>
		</div>
	{/if}
{/snippet}

<div class="dashboard">
	<header>
		<div class="logo"><Logo /></div>
		<div class="user-menu">
			<span>{$profile?.display_name || $user?.email}</span>
			<a href="/settings" class="btn quiet">Settings</a>
			<button class="btn quiet" onclick={handleSignOut}>Sign Out</button>
		</div>
	</header>

	<main>
		<div class="page-header">
			<h1>My Polls</h1>
			<a href="/polls/new" class="btn primary">Create Poll</a>
		</div>

		<div class="join-by-code">
			<h2>Join a Poll</h2>
			<p>Enter a 6-character code to join an existing poll</p>
			<form onsubmit={(e) => { e.preventDefault(); handleJoinByCode(); }}>
				<div class="join-input-group">
					<input
						type="text"
						bind:value={joinCode}
						placeholder="ABC123"
						maxlength="6"
						class="join-input"
						disabled={joinLoading}
					/>
					<button type="submit" class="btn primary" disabled={joinLoading}>
						{joinLoading ? 'Joining...' : 'Join Poll'}
					</button>
				</div>
				{#if joinError}
					<p class="error-message">{joinError}</p>
				{/if}
			</form>
		</div>

		{#if $pollsLoadError}
			<p class="error-message" role="alert">
				{$pollsLoadError}
				<button type="button" class="btn" onclick={() => loadMyPolls()}>Retry</button>
			</p>
		{/if}

		{#if $pollsLoading}
			<div class="loading">Loading polls...</div>
		{:else if $createdPolls.length === 0 && $joinedPolls.length === 0 && !$pollsLoadError}
			<div class="empty-state">
				<h2>No polls yet</h2>
				<p>Create your first poll to start scheduling meetings.</p>
				<a href="/polls/new" class="btn primary">Create Your First Poll</a>
			</div>
		{:else}
			{#if $createdPolls.length > 0}
				<h2 class="section-header">My Polls</h2>
				<div class="polls-grid">
					{#each $createdPolls as poll}
						<a href="/polls/{poll.id}" class="poll-card">
							<div class="poll-header">
								<div class="poll-title-group">
									<h3>{poll.title}</h3>
									<span class="badge badge-owner">Owner</span>
								</div>
								<span class="badge {getStatusBadgeClass(poll.status)}">{poll.status}</span>
							</div>
							{#if poll.description}
								<p class="poll-description">{poll.description}</p>
							{/if}
							<div class="poll-footer">
								<span class="time-range">{formatTimeRange(poll.id)}</span>
								<span class="participant-count">{participantLabel(poll.id)}</span>
							</div>
						</a>
					{/each}
				</div>
				{@render loadMore('owner', $createdPolls.length)}
			{/if}

			{#if $joinedPolls.length > 0}
				<h2 class="section-header">Polls I Joined</h2>
				<div class="polls-grid">
					{#each $joinedPolls as poll}
						<a href="/polls/{poll.id}" class="poll-card">
							<div class="poll-header">
								<h3>{poll.title}</h3>
								<span class="badge {getStatusBadgeClass(poll.status)}">{poll.status}</span>
							</div>
							{#if poll.description}
								<p class="poll-description">{poll.description}</p>
							{/if}
							<div class="poll-footer">
								<span class="time-range">{formatTimeRange(poll.id)}</span>
								<span class="participant-count">{participantLabel(poll.id)}</span>
							</div>
						</a>
					{/each}
				</div>
				{@render loadMore('member', $joinedPolls.length)}
			{/if}
		{/if}
	</main>
</div>

<style>
	.dashboard {
		min-height: 100vh;
	}

	header {
		display: flex;
		justify-content: space-between;
		align-items: center;
		gap: 1rem;
		flex-wrap: wrap;
		padding: 0.75rem 2rem;
		border-bottom: 1px solid var(--mf-line);
	}

	.user-menu {
		display: flex;
		align-items: center;
		flex-wrap: wrap;
		gap: 0.25rem;
		color: var(--mf-muted);
	}

	.user-menu span {
		margin-right: 0.5rem;
	}

	main {
		max-width: 1000px;
		margin: 0 auto;
		padding: 2rem;
	}

	.page-header {
		display: flex;
		justify-content: space-between;
		align-items: center;
		margin-bottom: 2rem;
	}

	.page-header h1 {
		margin: 0;
	}

	.section-header {
		margin: 2rem 0 1rem;
		font-size: 1.25rem;
		font-weight: 600;
	}

	.join-by-code {
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		padding: 1.5rem;
		border-radius: var(--mf-radius-card);
		margin-bottom: 2rem;
	}

	.join-by-code h2 {
		margin: 0 0 0.5rem;
		font-size: 1.25rem;
	}

	.join-by-code p {
		margin: 0 0 1rem;
		color: var(--mf-muted);
		font-size: 0.875rem;
	}

	.join-input-group {
		display: flex;
		gap: 0.75rem;
		align-items: flex-start;
	}

	.join-input {
		flex: 1;
		text-transform: uppercase;
		font-family: monospace;
		letter-spacing: 0.1em;
		max-width: 200px;
	}

	.join-input:disabled {
		background: var(--mf-sunken);
		cursor: not-allowed;
	}

	.error-message {
		margin: 0.75rem 0 0;
		color: var(--mf-danger);
		font-size: 0.875rem;
	}

	.loading {
		text-align: center;
		padding: 4rem;
		color: var(--mf-muted);
	}

	.empty-state {
		text-align: center;
		padding: 4rem 1.5rem;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
	}

	.empty-state h2 {
		margin: 0 0 0.5rem;
	}

	.empty-state p {
		margin: 0 0 1.5rem;
		color: var(--mf-muted);
	}

	.polls-grid {
		display: grid;
		grid-template-columns: repeat(auto-fill, minmax(300px, 1fr));
		gap: 1rem;
	}

	.poll-card {
		display: block;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
		padding: 1.25rem;
		text-decoration: none;
		color: inherit;
		transition: border-color 0.15s, box-shadow 0.15s;
	}

	.poll-card:hover {
		color: inherit;
		border-color: var(--mf-field);
		box-shadow: var(--mf-shadow);
	}

	.poll-header {
		display: flex;
		justify-content: space-between;
		align-items: flex-start;
		gap: 4px;
		margin-bottom: 0.5rem;
	}

	.poll-title-group {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		flex-wrap: wrap;
	}

	.poll-header h3 {
		margin: 0;
		font-size: 1.1875rem;
	}

	.badge {
		padding: 0.1875rem 0.625rem;
		border-radius: 999px;
		font-size: 0.75rem;
		font-weight: 600;
		text-transform: capitalize;
		flex-shrink: 0;
	}

	.badge-draft,
	.badge-archived {
		background: var(--mf-sunken);
		color: var(--mf-muted);
	}

	.badge-active,
	.badge-owner {
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
	}

	.badge-closed {
		background: var(--mf-warn-bg);
		color: var(--mf-ink);
	}

	.poll-description {
		margin: 0 0 0.75rem;
		color: var(--mf-muted);
		font-size: 0.875rem;
		display: -webkit-box;
		-webkit-line-clamp: 2;
		-webkit-box-orient: vertical;
		overflow: hidden;
	}

	.poll-footer {
		display: flex;
		justify-content: space-between;
		align-items: center;
		font-size: 0.8125rem;
		color: var(--mf-muted);
		margin-top: auto;
		padding-top: 0.5rem;
	}

	.time-range {
		color: var(--mf-muted);
		font-weight: 500;
	}

	.load-more {
		display: flex;
		align-items: center;
		justify-content: center;
		gap: 1rem;
		margin: 1rem 0 2rem;
		color: var(--mf-muted);
	}

	.participant-count,
	.poll-meta {
		color: var(--mf-muted);
	}

	.poll-meta {
		font-size: 0.8125rem;
	}
</style>
