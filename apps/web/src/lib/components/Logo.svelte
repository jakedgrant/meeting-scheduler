<script lang="ts">
	import { designTokens } from '$lib/design-tokens';

	/**
	 * The Meetful mark: a week of days, with the marigold one most people can make. It keeps its
	 * light colors in dark mode, like the iOS and Android marks. Without the wordmark it is
	 * decorative, for beside a heading that already names Meetful.
	 */
	let { size = 32, wordmark = true }: { size?: number; wordmark?: boolean } = $props();
	const { pine, 'pine-tint': pineTint, marigold } = designTokens.color;
</script>

<span class="logo">
	<svg width={size} height={size} viewBox="0 0 56 56" aria-hidden="true">
		<rect width="56" height="56" rx="16" fill={pine.light} />
		<g fill={pineTint.light}>
			<circle cx="17" cy="21" r="4" />
			<circle cx="28" cy="21" r="4" />
			<circle cx="39" cy="21" r="4" />
			<circle cx="17" cy="35" r="4" />
			<circle cx="39" cy="35" r="4" />
		</g>
		<circle cx="28" cy="35" r="7" fill={marigold.light} />
	</svg>
	{#if wordmark}<span class="wordmark">Meetful</span>{/if}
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
