<script lang="ts">
	import type { PollTimeOption } from '$lib/supabase';
	import type { ResponseSummary } from '$lib/response-summary';
	import { bestOptionId, countsLabel, LEADING_OPTION_COUNT, moreOptionsLabel } from '$lib/poll-results';
	import { optionDateLabel, optionTimeLabel } from '$lib/time-option-labels';
	import { previewOf } from '$lib/onboarding';
	import { currentZone } from '$lib/date-time';
	import TallyBar from '$lib/components/TallyBar.svelte';

	let {
		ranked,
		summaries,
		pollZone,
		now,
		yesNames,
		canPick,
		picking,
		onpick,
		onshowresponses
	}: {
		/** Best first, as rankTimeOptions orders them. */
		ranked: PollTimeOption[];
		/** Null while everyone's responses are loading. */
		summaries: ReadonlyMap<string, ResponseSummary> | null;
		pollZone: string;
		now: Date;
		/** Who said yes to each option, by option id. */
		yesNames: ReadonlyMap<string, string[]>;
		/** Whether the viewer may pick the day: the host, before a day is picked or while changing it. */
		canPick: boolean;
		picking: boolean;
		onpick: (option: PollTimeOption) => void;
		onshowresponses: (option: PollTimeOption) => void;
	} = $props();

	const viewerZone = currentZone();
	const bestId = $derived(bestOptionId(ranked, summaries));
	const dateLabel = (option: PollTimeOption) => optionDateLabel(option, pollZone, now, viewerZone);
	const timeLabel = (option: PollTimeOption) => optionTimeLabel(option, viewerZone);
	const initial = (name: string) => previewOf(name).initial ?? '?';

	const leading = $derived(ranked.slice(0, LEADING_OPTION_COUNT));
	const rest = $derived(ranked.slice(LEADING_OPTION_COUNT));
	let showsMoreResults = $state(false);
</script>

<ol class="results">
	{#each leading as option (option.id)}
		{@render result(option)}
	{/each}
</ol>
{#if rest.length > 0}
	<button type="button" class="disclosure" aria-expanded={showsMoreResults} aria-controls="more-results" onclick={() => (showsMoreResults = !showsMoreResults)}>
		<span>{moreOptionsLabel(rest.length, showsMoreResults)}</span>
		<span class="chevron" class:open={showsMoreResults} aria-hidden="true">&rsaquo;</span>
	</button>
	{#if showsMoreResults}
		<ol id="more-results" class="results" start={LEADING_OPTION_COUNT + 1}>
			{#each rest as option (option.id)}
				{@render result(option)}
			{/each}
		</ol>
	{/if}
{/if}

{#snippet result(option: PollTimeOption)}
	{@const summary = summaries?.get(option.id) ?? null}
	{@const best = option.id === bestId}
	<li class="card result" class:best>
		<div class="top">
			<button class="when" onclick={() => onshowresponses(option)} title="View everyone's responses">
				<span class="date">{dateLabel(option)}</span>
				<span class="time">{timeLabel(option)}</span>
			</button>
			{#if best}
				<span class="best-badge">Best day</span>
			{:else if canPick}
				<button class="btn secondary pick" onclick={() => onpick(option)} disabled={picking}
					aria-label={`Pick ${dateLabel(option)}, ${timeLabel(option)}`}>Pick</button>
			{/if}
		</div>
		<TallyBar {summary} thick={best} />
		{#if summary}
			<!-- The tally bar already reads these counts aloud. -->
			<p class="counts" class:strong={best} aria-hidden="true">
				{#if best}<strong>{summary.available} yes</strong> · {summary.maybe} maybe · {summary.unavailable} no{:else}{countsLabel(summary)}{/if}
			</p>
		{/if}
		{#if best}
			{@const names = yesNames.get(option.id) ?? []}
			{#if names.length > 0}
				<div class="yes-people" role="img" aria-label={`Yes: ${names.join(', ')}`}>
					{#each names.slice(0, 4) as name, index (index)}
						<span class="avatar" aria-hidden="true">{initial(name)}</span>
					{/each}
					{#if names.length > 4}
						<span class="more" aria-hidden="true">+{names.length - 4} more</span>
					{/if}
				</div>
			{/if}
			{#if canPick}
				<button class="btn primary pick-best" onclick={() => onpick(option)} disabled={picking}>
					{picking ? 'Picking...' : 'Pick this day'}
				</button>
			{/if}
		{/if}
	</li>
{/snippet}

<style>
	.results {
		display: flex;
		flex-direction: column;
		gap: 12px;
		margin: 0;
		padding: 0;
		list-style: none;
	}

	.result {
		display: flex;
		flex-direction: column;
		gap: 8px;
		padding: 14px;
	}

	.result.best {
		gap: 10px;
		border: 2px solid var(--mf-marigold);
	}

	.top {
		display: flex;
		justify-content: space-between;
		align-items: center;
		gap: 8px;
	}

	.when {
		display: flex;
		flex-direction: column;
		min-width: 0;
		padding: 0;
		border: none;
		background: none;
		color: inherit;
		font: inherit;
		text-align: left;
		cursor: pointer;
	}

	.date {
		font-weight: 600;
	}

	.best .date {
		font-size: 1.0625rem;
		font-weight: 700;
	}

	.time {
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.best-badge {
		flex-shrink: 0;
		padding: 4px 10px;
		border-radius: 999px;
		background: var(--mf-warn-bg);
		color: var(--mf-ink);
		font-size: 0.75rem;
		font-weight: 700;
	}

	.pick {
		flex-shrink: 0;
		min-height: 40px;
		padding: 0 14px;
		font-size: 0.875rem;
	}

	.counts {
		margin: 0;
		font-size: 0.8125rem;
		color: var(--mf-muted);
	}

	.counts.strong {
		font-size: 0.875rem;
		color: var(--mf-ink);
	}

	.yes-people {
		display: flex;
		align-items: center;
		gap: 4px;
	}

	.avatar {
		display: flex;
		align-items: center;
		justify-content: center;
		width: 28px;
		height: 28px;
		border-radius: 999px;
		background: var(--mf-yes);
		color: var(--mf-on-yes);
		font-size: 0.75rem;
		font-weight: 700;
	}

	.more {
		margin-left: 4px;
		font-size: 0.8125rem;
		color: var(--mf-muted);
	}

	.disclosure {
		display: flex;
		justify-content: space-between;
		align-items: center;
		width: 100%;
		min-height: 48px;
		margin-top: 12px;
		padding: 0 14px;
		border: none;
		border-radius: var(--mf-radius-button);
		background: none;
		color: var(--mf-pine);
		font: inherit;
		font-weight: 600;
		text-align: left;
		cursor: pointer;
	}

	.disclosure:focus-visible {
		outline: 3px solid var(--mf-pine);
		outline-offset: -3px;
	}

	.chevron {
		font-size: 1.5rem;
		transition: transform 0.15s;
	}

	.chevron.open {
		transform: rotate(90deg);
	}

	#more-results {
		margin-top: 12px;
	}

	.pick-best {
		width: 100%;
		min-height: 48px;
	}
</style>
