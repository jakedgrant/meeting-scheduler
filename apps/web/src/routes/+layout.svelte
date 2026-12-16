<script lang="ts">
	import { onMount } from 'svelte';
	import { authLoading } from '$lib/stores/auth';
	import { mountClientSession } from '$lib/client-session';
	import favicon from '$lib/assets/favicon.svg';
	import '@fontsource-variable/inter';
	import '@fontsource-variable/bricolage-grotesque/opsz.css';
	import '$lib/styles/app.css';
	import { designTokens } from '$lib/design-tokens';
	import LeaveToast from '$lib/components/LeaveToast.svelte';

	let { children } = $props();

	onMount(mountClientSession);
</script>

<svelte:head>
	<link rel="icon" href={favicon} />
	<meta name="theme-color" content={designTokens.color.paper.light} media="(prefers-color-scheme: light)" />
	<meta name="theme-color" content={designTokens.color.paper.dark} media="(prefers-color-scheme: dark)" />
	<title>Meetful</title>
</svelte:head>

<!-- authLoading is false on the server, so pages render in full there. The (info) pages
	ship no client JavaScript and rely on that: they never get a client to clear this. -->
{#if $authLoading}
	<div class="loading">
		<p>Loading...</p>
	</div>
{:else}
	{@render children()}
{/if}
<LeaveToast />

<style>
	.loading {
		color: var(--mf-muted);
		display: flex;
		justify-content: center;
		align-items: center;
		height: 100vh;
	}
</style>
