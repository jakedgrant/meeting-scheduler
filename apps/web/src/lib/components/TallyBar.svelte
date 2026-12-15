<script lang="ts">
	import { tallyLabel, tallySegments, type ResponseSummary } from '$lib/response-summary';

	/** Null while everyone's responses are loading, so the bar claims nothing. */
	let { summary, thick = false }: { summary: ResponseSummary | null; thick?: boolean } = $props();

	const segments = $derived(summary ? tallySegments(summary) : []);
</script>

<!-- Yes, maybe and no fill in their colors; no answer yet is a dashed outline. -->
<div class="tally" class:thick role="img" aria-label={summary ? tallyLabel(summary) : 'Loading responses'}>
	{#each segments as segment (segment.outcome)}
		<span class="segment {segment.outcome}" style:flex-grow={segment.count}></span>
	{:else}
		<span class="segment empty"></span>
	{/each}
</div>

<style>
	.tally {
		display: flex;
		gap: 3px;
		height: 8px;
	}

	.tally.thick {
		height: 10px;
	}

	.segment {
		flex: 1 1 0;
		box-sizing: border-box;
		border-radius: 2px;
	}

	.segment:first-child {
		border-top-left-radius: 4px;
		border-bottom-left-radius: 4px;
	}

	.segment:last-child {
		border-top-right-radius: 4px;
		border-bottom-right-radius: 4px;
	}

	.segment.available {
		background: var(--mf-yes);
	}

	.segment.maybe {
		background: var(--mf-maybe);
	}

	.segment.unavailable {
		background: var(--mf-no);
	}

	.segment.no_response {
		border: 2px dashed var(--mf-no);
	}

	.segment.empty {
		background: var(--mf-line);
	}
</style>
