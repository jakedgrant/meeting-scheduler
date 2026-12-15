<script lang="ts">
	import { participantName } from '$lib/poll-results';
	import { onMount, onDestroy } from 'svelte';
	import { page } from '$app/stores';
	import { goto } from '$app/navigation';
	import {
		currentPoll,
		currentPollTimeOptions,
		currentPollParticipants,
		currentPollResponses,
		pollsLoading,
		ownPollDetail
	} from '$lib/stores/polls';
	import { sessionIdentity } from '$lib/session-scope';
	import { allDayDate, formatCalendarDate } from '$lib/date-time';

	const pollId = $derived($page.params.id as string);
	const timeOptionId = $derived($page.params.timeOptionId as string);

	const timeOption = $derived(
		$currentPollTimeOptions.find((opt) => opt.id === timeOptionId)
	);

	const groupHeadings = [
		{ outcome: 'available', icon: '✓', title: 'Available' },
		{ outcome: 'maybe', icon: '?', title: 'Tentative' },
		{ outcome: 'unavailable', icon: '✗', title: 'Not Available' },
		{ outcome: 'no_response', icon: '–', title: 'No Response' }
	] as const;

	// Everyone in the poll, grouped by their answer to this option, by name within each group.
	// Null until responses load, so nobody shows as not responding before their answer arrives.
	const responseGroups = $derived.by(() => {
		if (!$currentPollResponses) return null;
		const answers = new Map($currentPollResponses
			.filter((response) => response.time_option_id === timeOptionId)
			.map((response) => [response.participant_id, response]));
		const people = $currentPollParticipants
			.map((participant) => {
				const response = answers.get(participant.id);
				return {
					outcome: response?.status ?? ('no_response' as const),
					participant_id: participant.id,
					participant_name: participantName(participant),
					note: response?.note ?? null
				};
			})
			.sort((a, b) => a.participant_name.localeCompare(b.participant_name));
		return groupHeadings.map((heading) => ({
			...heading,
			people: people.filter((person) => person.outcome === heading.outcome)
		}));
	});

	let mounted = $state(false);
	let detail: ReturnType<typeof ownPollDetail> | undefined;
	onMount(() => { detail = ownPollDetail(); mounted = true; });
	$effect(() => {
		const identity = $sessionIdentity.generation;
		if (mounted && pollId) void detail?.load(pollId);
	});
	onDestroy(() => detail?.dispose());

	function formatDateTime(isoString: string, isAllDay = false) {
		const date = new Date(isoString);
		const dateOptions: Intl.DateTimeFormatOptions = { weekday: 'long', month: 'long', day: 'numeric', year: 'numeric' };
		return {
			// An all-day option is a calendar date in the poll's zone.
			date: isAllDay && $currentPoll
				? formatCalendarDate(allDayDate({ start_time: isoString }, $currentPoll.timezone), dateOptions)
				: date.toLocaleDateString('en-US', dateOptions),
			time: date.toLocaleTimeString('en-US', {
				hour: 'numeric',
				minute: '2-digit'
			})
		};
	}

	function goBack() {
		goto(`/polls/${pollId}`);
	}
</script>

<div class="responses-detail">
	{#if !timeOption}
		<div class="loading">Loading...</div>
	{:else}
		{@const formatted = formatDateTime(timeOption.start_time, timeOption.is_all_day)}
		{@const endFormatted = formatDateTime(timeOption.end_time)}
		<header>
			<button class="back-link" onclick={goBack}>&larr; Back to Poll</button>
			<h1>Responses for Time Option</h1>
			<div class="time-option-info">
				<div class="date">{formatted.date}</div>
				<div class="time">
					{#if timeOption.is_all_day}
						All day
					{:else}
						{formatted.time} - {endFormatted.time}
					{/if}
				</div>
			</div>
		</header>

		<div class="responses-container">
			{#if !responseGroups && !$pollsLoading && !$currentPoll}
				<div class="no-responses" role="alert">
					<p>Responses could not be loaded.</p>
					<button class="retry" onclick={() => detail?.load(pollId)}>Retry</button>
				</div>
			{:else if !responseGroups}
				<div class="no-responses">Loading responses...</div>
			{:else if $currentPollParticipants.length === 0}
				<div class="no-responses">No participants yet</div>
			{:else}
				{#each responseGroups as group (group.outcome)}
					{#if group.people.length > 0}
						<div class="response-group">
							<h2 class="group-header {group.outcome}">
								<span class="status-icon">{group.icon}</span>
								{group.title} ({group.people.length})
							</h2>
							<ul class="response-list">
								{#each group.people as person (person.participant_id)}
									<li class="response-item">
										<span class="participant-name">{person.participant_name}</span>
										{#if person.note}
											<span class="note">{person.note}</span>
										{/if}
									</li>
								{/each}
							</ul>
						</div>
					{/if}
				{/each}
			{/if}
		</div>
	{/if}
</div>

<style>
	.responses-detail {
		max-width: 600px;
		margin: 0 auto;
		padding: 2rem;
	}

	.loading {
		text-align: center;
		padding: 4rem;
	}

	.back-link {
		background: none;
		border: none;
		color: var(--mf-muted);
		text-decoration: none;
		font-size: 0.875rem;
		cursor: pointer;
		padding: 0;
		display: inline-block;
		margin-bottom: 1rem;
	}

	.back-link:hover {
		color: var(--mf-ink);
	}

	header h1 {
		margin: 0 0 1rem;
		font-size: 1.5rem;
	}

	.time-option-info {
		background: var(--mf-sunken);
		padding: 1rem;
		border-radius: var(--mf-radius-card);
		margin-bottom: 2rem;
	}

	.time-option-info .date {
		font-weight: 600;
		font-size: 1.125rem;
		margin-bottom: 0.25rem;
	}

	.time-option-info .time {
		color: var(--mf-muted);
		font-size: 1rem;
	}

	.responses-container {
		display: flex;
		flex-direction: column;
		gap: 1.5rem;
	}

	.no-responses {
		text-align: center;
		padding: 3rem;
		color: var(--mf-muted);
		background: var(--mf-sunken);
		border-radius: var(--mf-radius-card);
	}

	.no-responses p {
		margin: 0 0 1rem;
	}

	.retry {
		padding: 0.5rem 1rem;
		min-height: 44px;
		border: 1.5px solid var(--mf-field);
		border-radius: var(--mf-radius-button);
		background: var(--mf-card);
		color: var(--mf-pine);
		font-weight: 600;
		font: inherit;
		cursor: pointer;
	}

	.response-group {
		background: var(--mf-card);
		border-radius: var(--mf-radius-card);
		border: 1px solid var(--mf-line);
		overflow: hidden;
	}

	.group-header {
		margin: 0;
		padding: 1rem 1.25rem;
		font-size: 1rem;
		font-weight: 600;
		display: flex;
		align-items: center;
		gap: 0.5rem;
	}

	.group-header.available {
		background: var(--mf-yes);
		color: var(--mf-on-yes);
	}

	.group-header.maybe {
		background: var(--mf-maybe);
		color: var(--mf-on-maybe);
	}

	.group-header.unavailable {
		background: var(--mf-no);
		color: var(--mf-on-no);
	}

	/* No answer yet is an outline, as in the tally bar. */
	.group-header.no_response {
		background: var(--mf-card);
		color: var(--mf-muted);
		border-bottom: 2px dashed var(--mf-no);
	}

	.status-icon {
		font-size: 1.125rem;
	}

	.response-list {
		list-style: none;
		padding: 0;
		margin: 0;
	}

	.response-item {
		padding: 0.875rem 1.25rem;
		border-bottom: 1px solid var(--mf-line);
		display: flex;
		flex-direction: column;
		gap: 0.25rem;
	}

	.response-item:last-child {
		border-bottom: none;
	}

	.participant-name {
		font-weight: 500;
	}

	.note {
		font-size: 0.875rem;
		color: var(--mf-muted);
		font-style: italic;
	}
</style>
