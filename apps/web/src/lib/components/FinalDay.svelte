<script lang="ts">
	import type { ResponseSummary } from '$lib/response-summary';

	let {
		month,
		day,
		dateLabel,
		detail,
		summary,
		onaddgoogle,
		onaddics,
		onchange
	}: {
		/** "JAN" and "15", for the date tile. */
		month: string;
		day: string;
		/** "Thursday, January 15". */
		dateLabel: string;
		/** The time and place: "7–8:30 PM · Dana's house". */
		detail: string;
		/** Null while everyone's responses are loading, or when the day is no longer an option. */
		summary: ResponseSummary | null;
		onaddgoogle: () => void;
		onaddics: () => void;
		/** Present for the host, who can pick another day. */
		onchange?: () => void;
	} = $props();
</script>

<section class="final" aria-labelledby="final-title">
	<div class="picked">
		<p class="eyebrow" id="final-title">It's set</p>
		<div class="day">
			<div class="tile" aria-hidden="true">
				<span class="month">{month}</span>
				<span class="number">{day}</span>
			</div>
			<div class="when">
				<h2>{dateLabel}</h2>
				{#if detail}<p>{detail}</p>{/if}
			</div>
		</div>
		{#if summary}
			<p class="coming">
				{summary.available} can come{summary.maybe > 0 ? `, ${summary.maybe} maybe` : ''}.
			</p>
		{/if}
	</div>

	<div class="card actions">
		<h3>Add it to your calendar</h3>
		<button class="btn" onclick={onaddgoogle}>Google Calendar</button>
		<button class="btn" onclick={onaddics}>Apple or Outlook (.ics file)</button>
	</div>


	{#if onchange}
		<button id="change-day" class="btn quiet change" onclick={onchange}>Change the day</button>
	{/if}
</section>

<style>
	.final {
		display: flex;
		flex-direction: column;
		gap: 12px;
	}

	.picked {
		display: flex;
		flex-direction: column;
		gap: 12px;
		padding: 20px;
		border-radius: var(--mf-radius-card);
		background: var(--mf-pine);
		color: var(--mf-on-pine);
	}

	.eyebrow {
		display: flex;
		align-items: center;
		gap: 8px;
		margin: 0;
		font-size: 0.875rem;
		font-weight: 700;
	}

	/* The marigold dot marks the day that works. */
	.eyebrow::before {
		content: '';
		width: 10px;
		height: 10px;
		border-radius: 999px;
		background: var(--mf-marigold);
	}

	.day {
		display: flex;
		align-items: center;
		gap: 14px;
	}

	.tile {
		display: flex;
		flex-direction: column;
		align-items: center;
		justify-content: center;
		flex-shrink: 0;
		width: 64px;
		height: 68px;
		border-radius: 12px;
		background: var(--mf-card);
		color: var(--mf-ink);
	}

	.month {
		font-size: 0.75rem;
		font-weight: 700;
		letter-spacing: 0.06em;
		color: var(--mf-pine);
	}

	.number {
		font: 800 1.75rem/1 var(--mf-font-display);
	}

	.when h2 {
		margin: 0;
		font-size: 1.375rem;
		color: inherit;
	}

	.when p,
	.coming {
		margin: 0;
	}

	.actions {
		display: flex;
		flex-direction: column;
		gap: 8px;
		padding: 16px;
	}

	.actions h3 {
		margin: 0;
		font-size: 1rem;
	}

	.change {
		align-self: center;
	}
</style>
