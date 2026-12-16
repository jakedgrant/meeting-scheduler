<script lang="ts">
	import { onDestroy, onMount } from 'svelte';
	import { page } from '$app/stores';
	import TallyBar from '$lib/components/TallyBar.svelte';
	import { user } from '$lib/stores/auth';
	import {
		currentGuest, currentPoll, currentPollParticipants, currentPollResponses, currentPollTimeOptions,
		ownPollDetail, pollRefreshError, pollsLoading
	} from '$lib/stores/polls';
	import { sessionIdentity } from '$lib/session-scope';
	import { leaveUndone } from '$lib/leave-save';
	import { rankTimeOptions, responseSummaries } from '$lib/response-summary';
	import { answeredLabel, bestOptionId, countsLabel, participantName, waitingLine, yesNamesByOption } from '$lib/poll-results';
	import { initials, optionCard, spokenTime, statusLabels, type OptionCard } from '$lib/swipe-poll';
	import { calendarDate, currentZone, formatCalendarDate } from '$lib/date-time';

	// Native share links use uppercase UUIDs; Postgres returns lowercase UUID strings.
	const pollId = $derived(($page.params.id as string).toLowerCase());
	const viewerZone = currentZone();
	const MAX_FACES = 4;

	const myParticipant = $derived($user
		? $currentPollParticipants.find(participant => participant.user_id === $user?.id)
		: $currentPollParticipants.find(participant => participant.id === $currentGuest?.participantId));
	// The viewer's saved answers, never a draft: a draft is saved on the way here.
	const myAnswers = $derived(new Map(($currentPollResponses ?? [])
		.filter(response => response.participant_id === myParticipant?.id)
		.map(response => [response.time_option_id, response.status])));
	const summaries = $derived(responseSummaries($currentPollTimeOptions, $currentPollParticipants, $currentPollResponses));
	const ranked = $derived(rankTimeOptions($currentPollTimeOptions, summaries));
	const bestId = $derived(bestOptionId(ranked, summaries));
	const yesNames = $derived(yesNamesByOption($currentPollParticipants, $currentPollResponses ?? []));
	const positions = $derived(new Map($currentPollTimeOptions.map((option, index) => [option.id, index + 1])));
	const host = $derived($currentPollParticipants.find(participant => participant.user_id === $currentPoll?.creator_id));

	// "Book club · 7 of 9 answered · closes Fri, Jan 9".
	const metaLine = $derived.by(() => {
		const poll = $currentPoll;
		if (!poll) return '';
		const closes = poll.closes_at && poll.status === 'active' ? Date.parse(poll.closes_at) : null;
		const closesLabel = closes === null ? null
			: formatCalendarDate(calendarDate(new Date(closes - 1000), poll.timezone), { weekday: 'short', month: 'short', day: 'numeric' });
		// The page reads the poll fresh each visit, so the time it opened is enough to tell past due.
		return [poll.title, $currentPollParticipants.length ? answeredLabel($currentPollParticipants) : null,
			closes !== null ? `${closes <= Date.now() ? 'closed' : 'closes'} ${closesLabel}` : null].filter(Boolean).join(' · ');
	});

	// "Still waiting on Sam and Priya. Dana picks the final day."
	const footer = $derived.by(() => {
		const waiting = $currentPoll?.status === 'active' ? waitingLine($currentPollParticipants) : null;
		const picker = host ? `${host.id === myParticipant?.id ? 'You pick' : `${participantName(host)} picks`} the final day.` : null;
		return [waiting ? `${waiting}.` : null, picker].filter(Boolean).join(' ');
	});

	let mounted = $state(false);
	let detail: ReturnType<typeof ownPollDetail> | undefined;
	onMount(() => { detail = ownPollDetail(); mounted = true; });
	onDestroy(() => detail?.dispose());

	// Fresh results every time the page opens, and again after an Undo of the save on the way here.
	$effect(() => {
		const identity = $sessionIdentity.generation;
		const undone = $leaveUndone;
		if (mounted && pollId) void detail?.load(pollId);
	});

	function cardLabel(option: (typeof ranked)[number], card: OptionCard) {
		const summary = summaries?.get(option.id);
		const answer = myAnswers.get(option.id);
		return [
			`${card.long}, ${spokenTime(card.time)}.`,
			option.id === bestId ? 'Best so far.' : null,
			summary ? `${summary.available} yes, ${summary.maybe} maybe, ${summary.unavailable} no, ${summary.noResponse} waiting.` : null,
			answer ? `You: ${statusLabels[answer]}.` : null,
			option.id === bestId && yesNames.get(option.id)?.length ? facesLabel(yesNames.get(option.id) ?? []) : null
		].filter(Boolean).join(' ');
	}

	function facesLabel(names: string[]) {
		const shown = names.slice(0, MAX_FACES);
		const more = names.length - shown.length;
		return `Said yes: ${new Intl.ListFormat('en-US', { type: 'conjunction' }).format(more ? [...shown, `${more} more`] : shown)}.`;
	}
</script>

<div class="results-page">
	<header>
		<a href="/polls/{pollId}" class="back-link">
			<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" aria-hidden="true"><path d="M15 5l-7 7 7 7" /></svg>
			Your answers
		</a>
		<h1>Group results</h1>
		<p class="meta">{metaLine}</p>
	</header>

	{#if $pollRefreshError}
		<p class="error" role="alert">{$pollRefreshError}</p>
		<button class="btn secondary" onclick={() => detail?.load(pollId)}>Retry</button>
	{/if}

	{#if $pollsLoading && !$currentPoll}
		<p class="status">Loading results…</p>
	{:else if $currentPoll}
		<main>
			<div class="legend-row">
				<h2>Best first</h2>
				<div class="legend" aria-hidden="true">
					<span><span class="dot available"></span>Yes</span>
					<span><span class="dot maybe"></span>Maybe</span>
					<span><span class="dot unavailable"></span>No</span>
				</div>
			</div>
			<ul class="options">
				{#each ranked as option (option.id)}
					{@const card = optionCard(option, positions.get(option.id) ?? 0, $currentPoll.timezone, viewerZone)}
					{@const summary = summaries?.get(option.id) ?? null}
					{@const answer = myAnswers.get(option.id)}
					{@const best = option.id === bestId}
					{@const names = yesNames.get(option.id) ?? []}
					<!-- One element for screen readers: its label carries the date, counts and your answer. -->
					<li class="option" class:best>
						<div class="option-body" role="group" aria-label={cardLabel(option, card)}>
						<div class="option-head" aria-hidden="true">
							<div class="when">
								<h3>{card.short}</h3>
								<p>{card.time}</p>
							</div>
							{#if best}<span class="best-badge">Best so far</span>{/if}
						</div>
						<div aria-hidden="true"><TallyBar {summary} /></div>
						<div class="counts-row" aria-hidden="true">
							<p>{#if summary}{countsLabel(summary)}{:else}Loading…{/if}</p>
							{#if answer}<span class="you {answer}">You: {statusLabels[answer]}</span>{/if}
						</div>
						{#if best && names.length}
							<div class="faces" aria-hidden="true">
								{#each names.slice(0, MAX_FACES) as name, index (index)}
									<span class="face" aria-hidden="true">{initials(name)}</span>
								{/each}
								{#if names.length > MAX_FACES}<span class="more" aria-hidden="true">+{names.length - MAX_FACES} more</span>{/if}
							</div>
						{/if}
						</div>
					</li>
				{/each}
			</ul>
			{#if footer}<p class="footer">{footer}</p>{/if}
		</main>
	{:else}
		<p class="status">This poll couldn't be loaded.</p>
		<button class="btn secondary" onclick={() => detail?.load(pollId)}>Retry</button>
	{/if}
</div>

<style>
	.results-page {
		max-width: 640px;
		margin: 0 auto;
		padding: 1rem 1.25rem 6rem;
		display: flex;
		flex-direction: column;
		gap: 12px;
	}

	header {
		position: sticky;
		top: 0;
		z-index: 2;
		display: flex;
		flex-direction: column;
		gap: 4px;
		padding-bottom: 8px;
		background: var(--mf-paper);
	}

	.back-link {
		align-self: flex-start;
		display: inline-flex;
		align-items: center;
		gap: 4px;
		min-height: 44px;
		margin-left: -8px;
		padding: 0 8px;
		font-weight: 600;
		text-decoration: none;
	}

	h1 {
		margin: 0;
		font-size: 1.625rem;
		line-height: 32px;
	}

	.meta,
	.status,
	.footer {
		margin: 0;
		font-size: 0.875rem;
		line-height: 20px;
		color: var(--mf-muted);
	}

	.error {
		color: var(--mf-danger);
		font-size: 0.875rem;
	}

	main {
		display: flex;
		flex-direction: column;
		gap: 12px;
	}

	.legend-row {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}

	h2 {
		margin: 0;
		font: 600 0.875rem/20px var(--mf-font-body);
		color: var(--mf-muted);
	}

	.legend {
		display: flex;
		gap: 10px;
		font-size: 0.75rem;
		font-weight: 600;
		color: var(--mf-muted);
	}

	.legend > span {
		display: flex;
		align-items: center;
		gap: 4px;
	}

	.dot {
		width: 8px;
		height: 8px;
		border-radius: 999px;
	}

	.dot.available { background: var(--mf-yes); }
	.dot.maybe { background: var(--mf-maybe); }
	.dot.unavailable { background: var(--mf-no); }

	.options {
		margin: 0;
		padding: 0;
		list-style: none;
		display: flex;
		flex-direction: column;
		gap: 12px;
	}

	.option {
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
		padding: 14px;
		display: flex;
		flex-direction: column;
		gap: 10px;
	}

	.option-body {
		display: flex;
		flex-direction: column;
		gap: 10px;
	}

	.option.best {
		border: 2px solid var(--mf-marigold);
	}

	.option-head {
		display: flex;
		justify-content: space-between;
		align-items: flex-start;
		gap: 8px;
	}

	.when {
		min-width: 0;
	}

	h3 {
		margin: 0;
		font: 700 1rem/21px var(--mf-font-body);
	}

	.when p {
		margin: 2px 0 0;
		font-size: 0.8125rem;
		line-height: 18px;
		color: var(--mf-muted);
	}

	.best-badge {
		flex: none;
		font-size: 0.75rem;
		font-weight: 700;
		padding: 4px 10px;
		border-radius: 999px;
		background: var(--mf-warn-bg);
		color: var(--mf-warn-ink);
	}

	.counts-row {
		display: flex;
		justify-content: space-between;
		align-items: center;
		gap: 8px;
	}

	.counts-row p {
		margin: 0;
		font-size: 0.875rem;
		line-height: 20px;
	}

	.you {
		flex: none;
		min-height: 26px;
		padding: 0 9px;
		border-radius: 999px;
		display: inline-flex;
		align-items: center;
		font-size: 0.75rem;
		font-weight: 600;
	}

	.you.available { background: var(--mf-yes-tint); color: var(--mf-yes); }
	.you.maybe { background: var(--mf-maybe-tint); color: var(--mf-maybe-ink); }
	.you.unavailable { background: var(--mf-sunken); color: var(--mf-unavailable-ink); }

	.faces {
		display: flex;
		align-items: center;
		gap: 4px;
	}

	.face {
		width: 28px;
		height: 28px;
		border-radius: 999px;
		background: var(--mf-yes-tint);
		color: var(--mf-yes);
		font-size: 0.75rem;
		font-weight: 700;
		display: flex;
		align-items: center;
		justify-content: center;
	}

	.more {
		margin-left: 4px;
		font-size: 0.8125rem;
		color: var(--mf-muted);
	}
</style>
