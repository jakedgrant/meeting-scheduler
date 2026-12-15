<script lang="ts">
	/** The Meetful mark: a week of days, with the marigold one most people can make. */
	let { size = 32, wordmark = true }: { size?: number; wordmark?: boolean } = $props();
</script>

<span class="logo">
	<svg width={size} height={size} viewBox="0 0 56 56" aria-hidden="true">
		<rect width="56" height="56" rx="16" fill="#1F5D50" />
		<g fill="#E3EFEB">
			<circle cx="17" cy="21" r="4" />
			<circle cx="28" cy="21" r="4" />
			<circle cx="39" cy="21" r="4" />
			<circle cx="17" cy="35" r="4" />
			<circle cx="39" cy="35" r="4" />
		</g>
		<circle cx="28" cy="35" r="7" fill="#F4B740" />
	</svg>
	{#if wordmark}<span class="wordmark">Meetful</span>{:else}<span class="visually-hidden">Meetful</span>{/if}
</span>

<style>
	.logo {
		display: inline-flex;
		align-items: center;
		gap: 0.625rem;
	}

	svg {
		flex: none;
	}

	.wordmark {
		font-family: var(--mf-font-display);
		font-weight: 800;
		font-size: 1.375rem;
		letter-spacing: -0.02em;
		color: var(--mf-ink);
	}
</style>
