<script lang="ts">
	import { onDestroy } from 'svelte';
	import { leaveToast, leaveUndone, showLeaveToast, UNDONE_TOAST_MS, UPDATED_TOAST_MS } from '$lib/leave-save';

	let timer: ReturnType<typeof setTimeout> | undefined;
	let undoing = $state(false);
	let failedUndo = $state(false);

	// Each toast gets its own timer: "Response updated" and a failure stay 8 seconds, "Changes undone" 2.
	$effect(() => {
		const toast = $leaveToast;
		clearTimeout(timer);
		failedUndo = false;
		if (!toast) return;
		const id = toast.id;
		timer = setTimeout(() => leaveToast.update(current => current?.id === id ? null : current),
			toast.kind === 'undone' ? UNDONE_TOAST_MS : UPDATED_TOAST_MS);
	});

	onDestroy(() => clearTimeout(timer));

	async function undo() {
		const toast = $leaveToast;
		if (toast?.kind !== 'updated' || undoing) return;
		undoing = true;
		clearTimeout(timer);
		try {
			if (await toast.undo()) {
				leaveUndone.update(count => count + 1);
				showLeaveToast({ kind: 'undone', pollId: toast.pollId });
			} else {
				failedUndo = true;
			}
		} finally {
			undoing = false;
		}
	}
</script>

<!-- Always in the page, so the live region exists before its message arrives. -->
<div class="toast-region" aria-live="polite">
	{#if $leaveToast}
		<div class="toast" role="status">
			{#if $leaveToast.kind === 'failed'}
				<span>Couldn't save your changes</span>
				<a class="toast-action" href="/polls/{$leaveToast.pollId}">Open poll</a>
			{:else if $leaveToast.kind === 'undone'}
				<span>Changes undone</span>
			{:else}
				<span class="message">
					<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>
					{failedUndo ? "Couldn't undo. Try again" : 'Response updated'}
				</span>
				<button class="toast-action" onclick={undo} disabled={undoing}>Undo</button>
			{/if}
		</div>
	{/if}
</div>

<style>
	.toast-region {
		position: fixed;
		left: 16px;
		right: 16px;
		bottom: calc(28px + env(safe-area-inset-bottom));
		z-index: 20;
		display: flex;
		justify-content: center;
		pointer-events: none;
	}

	/* A dark pill in both themes, as the design shows it. */
	.toast {
		pointer-events: auto;
		width: 100%;
		max-width: 480px;
		min-height: 52px;
		box-sizing: border-box;
		padding: 6px 8px 6px 16px;
		border-radius: 14px;
		background: #1c2321;
		color: #ffffff;
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 12px;
		box-shadow: 0 8px 24px rgba(28, 35, 33, 0.25);
		font-size: 0.9375rem;
		font-weight: 600;
	}

	.message {
		display: flex;
		align-items: center;
		gap: 8px;
	}

	.message svg {
		color: #7dc9b5;
	}

	.toast-action {
		min-height: 44px;
		padding: 0 14px;
		border: none;
		border-radius: 10px;
		background: none;
		color: #7dc9b5;
		font: 700 0.9375rem var(--mf-font-body);
		text-decoration: none;
		display: inline-flex;
		align-items: center;
		cursor: pointer;
	}

	.toast-action:focus-visible {
		outline: 2px solid #7dc9b5;
		outline-offset: 2px;
	}
</style>
