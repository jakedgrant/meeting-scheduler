<script lang="ts">
	import { tick } from 'svelte';
	import type { AvailabilityStatus } from '$lib/supabase';
	import { countChips, spokenTime, statusCounts, statusLabels, type OptionCard } from '$lib/swipe-poll';

	const MAX_COMMENT_LENGTH = 500;
	const COUNTER_FROM = 450;

	let {
		returning,
		saving,
		stackSaveError,
		savedLabel,
		rows,
		hostName,
		draftComment,
		savedComment,
		disabled = false,
		answersOpen = $bindable(false),
		openRow = $bindable(null),
		commentOpen = $bindable(false),
		onpick,
		oncomment,
		onretry,
		onresults
	}: {
		/** Opened after saving earlier, rather than just after finishing the stack. */
		returning: boolean;
		saving: boolean;
		/** The save after the stack failed; nothing is saved yet, so the draft waits for a retry. */
		stackSaveError: boolean;
		savedLabel: string | null;
		rows: { card: OptionCard; status: AvailabilityStatus; saved: AvailabilityStatus | null }[];
		hostName: string;
		draftComment: string;
		savedComment: string | null;
		disabled?: boolean;
		answersOpen?: boolean;
		openRow?: string | null;
		commentOpen?: boolean;
		onpick: (id: string, status: AvailabilityStatus) => void;
		oncomment: (value: string) => void;
		onretry: () => void;
		onresults: () => void;
	} = $props();

	let heading: HTMLHeadingElement | undefined = $state();
	let commentField: HTMLTextAreaElement | undefined = $state();

	const chips = $derived(countChips(statusCounts(rows.map(row => row.status))));
	const heroTitle = $derived(returning ? 'Your answers are in' : 'You filled out every time');
	const heroText = $derived(
		returning
			? savedLabel ? `${savedLabel}. Change any time below.` : 'Change any time below.'
			: saving ? 'Saving…' : stackSaveError ? "Couldn't save. Try again" : 'Your availability is saved.'
	);

	export function focusHeading() {
		heading?.focus();
	}

	const icons: Record<AvailabilityStatus, string> = {
		available: 'M5 12.5l4.5 4.5L19 7.5',
		maybe: 'M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.6.3-1 .8-1 1.5v.7M12 17.5v.1',
		unavailable: 'M6.5 6.5l11 11M17.5 6.5l-11 11'
	};

	function rowLabel(row: (typeof rows)[number]) {
		const edited = row.saved && row.saved !== row.status ? ` Edited, was ${statusLabels[row.saved]}.` : '';
		return `${row.card.long}, ${spokenTime(row.card.time)}: ${statusLabels[row.status]}.${edited}`;
	}

	async function pick(id: string, status: AvailabilityStatus) {
		onpick(id, status);
		openRow = null;
		await tick();
		document.getElementById(`answer-row-${id}`)?.focus();
	}

	async function openComment() {
		oncomment(draftComment || savedComment || '');
		commentOpen = true;
		await tick();
		commentField?.focus();
	}

	// Esc closes an open row and returns to it.
	async function rowsKeydown(event: KeyboardEvent) {
		if (event.key !== 'Escape' || !openRow) return;
		const id = openRow;
		openRow = null;
		await tick();
		document.getElementById(`answer-row-${id}`)?.focus();
	}
</script>

<div class="finished">
	<div class="check" aria-hidden="true">
		<svg width="30" height="30" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>
	</div>
	<h2 bind:this={heading} tabindex="-1">{heroTitle}</h2>
	<p class="hero-text" class:error={!returning && stackSaveError}>{heroText}</p>
	{#if !returning && stackSaveError && !saving}
		<button class="btn primary" onclick={onretry}>Try again</button>
	{/if}
	{#if chips.length}
		<ul class="chips" aria-label="Answer counts">
			{#each chips as chip (chip.status)}
				<li class="chip-count"><span class="dot {chip.status}" aria-hidden="true"></span>{chip.label}</li>
			{/each}
		</ul>
	{/if}

	<div class="answers-card">
		<button class="answers-toggle" aria-expanded={answersOpen} aria-controls="your-answers" onclick={() => { answersOpen = !answersOpen; }}>
			<span>Your answers</span>
			<span class="toggle-label">
				{answersOpen ? 'Hide' : 'Show'}
				<svg class="chevron" class:open={answersOpen} width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
			</span>
		</button>
		{#if answersOpen}
			<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
			<div id="your-answers" role="list" onkeydown={rowsKeydown}>
				<p class="answers-hint">Tap a time to change your answer.</p>
				{#each rows as row (row.card.id)}
					{@const open = openRow === row.card.id}
					{@const edited = !!row.saved && row.saved !== row.status}
					<div class="answer-row" class:open role="listitem">
						<button
							id="answer-row-{row.card.id}"
							class="row-button"
							aria-expanded={open}
							aria-label={rowLabel(row)}
							{disabled}
							onclick={() => { openRow = open ? null : row.card.id; }}
						>
							<span class="row-when">
								<span class="row-day">{row.card.short}</span>
								<span class="row-time">{row.card.time}</span>
								{#if edited && row.saved}
									<span class="row-edited"><span class="edited-dot"></span>Edited · was {statusLabels[row.saved]}</span>
								{/if}
							</span>
							<span class="pill {row.status}">
								<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={icons[row.status]} /></svg>
								{statusLabels[row.status]}
							</span>
						</button>
						{#if open}
							<div class="choices" role="radiogroup" aria-label="Change answer for {row.card.long}">
								{#each ['unavailable', 'maybe', 'available'] as const as choice (choice)}
									<button
										class="choice {choice}"
										class:selected={choice === row.status}
										role="radio"
										aria-checked={choice === row.status}
										onclick={() => pick(row.card.id, choice)}
									>
										<svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={icons[choice]} /></svg>
										{statusLabels[choice]}
									</button>
								{/each}
							</div>
						{/if}
					</div>
				{/each}
			</div>
		{/if}
	</div>

	{#if commentOpen}
		<div class="comment-field">
			<label for="participant-comment">Comment for {hostName}</label>
			<textarea
				id="participant-comment"
				bind:this={commentField}
				rows="3"
				maxlength={MAX_COMMENT_LENGTH}
				value={draftComment}
				oninput={event => oncomment(event.currentTarget.value)}
				placeholder="Saturdays are hard, but I can make weeknights work"
				{disabled}
			></textarea>
			{#if draftComment.length >= COUNTER_FROM}
				<p class="counter" aria-live="polite">{draftComment.length}/{MAX_COMMENT_LENGTH}</p>
			{/if}
		</div>
	{:else if savedComment}
		<div class="saved-comment">
			<div class="saved-comment-head">
				<span>Your comment</span>
				<button aria-label="Edit your comment" onclick={openComment} {disabled}>Edit</button>
			</div>
			<p>{savedComment}</p>
		</div>
	{:else}
		<button class="add-comment" onclick={openComment} {disabled}>
			<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" aria-hidden="true"><path d="M12 5v14M5 12h14" /></svg>
			Add a comment
		</button>
	{/if}

	<button class="results-button" onclick={onresults}>
		<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 20V10M12 20V4M19 20v-7" /></svg>
		See group results
	</button>
</div>

<style>
	.finished {
		padding: 8px 4px 24px;
		display: flex;
		flex-direction: column;
		align-items: center;
		text-align: center;
		gap: 14px;
	}

	.check {
		width: 60px;
		height: 60px;
		border-radius: 999px;
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
		display: flex;
		align-items: center;
		justify-content: center;
	}

	h2 {
		margin: 0;
		font: 800 1.75rem/34px var(--mf-font-display);
		letter-spacing: -0.02em;
	}

	h2:focus {
		outline: none;
	}

	h2:focus-visible {
		outline: 2px solid var(--mf-pine);
		outline-offset: 2px;
	}

	.hero-text {
		margin: 0;
		font-size: 0.9375rem;
		line-height: 22px;
		color: var(--mf-muted);
	}

	.hero-text.error {
		color: var(--mf-danger);
	}

	.chips {
		margin: 0;
		padding: 0;
		list-style: none;
		display: flex;
		flex-wrap: wrap;
		justify-content: center;
		gap: 8px;
	}

	.chip-count {
		min-height: 30px;
		padding: 0 10px;
		border-radius: 999px;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		display: inline-flex;
		align-items: center;
		gap: 6px;
		font-size: 0.8125rem;
		font-weight: 600;
	}

	.dot {
		width: 9px;
		height: 9px;
		border-radius: 999px;
	}

	.dot.available { background: var(--mf-yes); }
	.dot.maybe { background: var(--mf-maybe); }
	.dot.unavailable { background: var(--mf-unavailable); }

	.answers-card {
		width: 100%;
		margin-top: 4px;
		box-sizing: border-box;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
		overflow: hidden;
		text-align: left;
	}

	.answers-toggle {
		width: 100%;
		min-height: 52px;
		padding: 0 16px;
		border: none;
		background: none;
		display: flex;
		align-items: center;
		justify-content: space-between;
		font: 600 0.9375rem var(--mf-font-body);
		cursor: pointer;
	}

	.toggle-label {
		display: flex;
		align-items: center;
		gap: 6px;
		color: var(--mf-pine);
		font-size: 0.875rem;
	}

	.chevron {
		transition: transform 200ms ease;
	}

	.chevron.open {
		transform: rotate(180deg);
	}

	@media (prefers-reduced-motion: reduce) {
		.chevron { transition: none; }
	}

	.answers-hint {
		margin: 0;
		padding: 0 16px 10px;
		font-size: 0.8125rem;
		line-height: 18px;
		color: var(--mf-muted);
	}

	.answer-row {
		border-top: 1px solid var(--mf-line);
	}

	.answer-row.open {
		background: var(--mf-paper);
	}

	.row-button {
		width: 100%;
		min-height: 44px;
		padding: 10px 16px;
		border: none;
		background: none;
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 12px;
		text-align: left;
		font: inherit;
		cursor: pointer;
	}

	.row-when {
		min-width: 0;
		display: flex;
		flex-direction: column;
	}

	.row-day {
		font-size: 0.9375rem;
		line-height: 20px;
		font-weight: 600;
	}

	.row-time {
		font-size: 0.8125rem;
		line-height: 18px;
		color: var(--mf-muted);
	}

	.row-edited {
		display: flex;
		align-items: center;
		gap: 5px;
		margin-top: 2px;
		font-size: 0.75rem;
		line-height: 16px;
		font-weight: 600;
		color: var(--mf-pine);
	}

	.edited-dot {
		width: 6px;
		height: 6px;
		border-radius: 999px;
		background: var(--mf-pine);
	}

	.pill {
		flex: none;
		min-height: 30px;
		padding: 0 10px;
		border-radius: 999px;
		display: inline-flex;
		align-items: center;
		gap: 5px;
		font-size: 0.8125rem;
		font-weight: 600;
	}

	.pill.available { background: var(--mf-yes-tint); color: var(--mf-yes); }
	.pill.maybe { background: var(--mf-maybe-tint); color: var(--mf-maybe-ink); }
	.pill.unavailable { background: var(--mf-sunken); color: var(--mf-unavailable-ink); }

	.choices {
		padding: 0 16px 12px;
		display: flex;
		gap: 8px;
	}

	.choice {
		flex: 1;
		min-width: 0;
		min-height: 44px;
		padding: 0 4px;
		border-radius: var(--mf-radius-field);
		border: 1.5px solid var(--mf-field);
		background: var(--mf-card);
		color: var(--mf-muted);
		font: 600 0.8125rem var(--mf-font-body);
		display: flex;
		align-items: center;
		justify-content: center;
		gap: 4px;
		cursor: pointer;
	}

	.choice.selected.available { background: var(--mf-yes-tint); color: var(--mf-yes); border-color: var(--mf-yes); }
	.choice.selected.maybe { background: var(--mf-maybe-tint); color: var(--mf-maybe-ink); border-color: var(--mf-maybe-ink); }
	.choice.selected.unavailable { background: var(--mf-sunken); color: var(--mf-unavailable-ink); border-color: var(--mf-unavailable-ink); }

	/* At large text the three choices stack. */
	@media (max-width: 340px) {
		.choices { flex-direction: column; }
	}

	.add-comment {
		min-height: 44px;
		padding: 0 14px;
		border: none;
		background: none;
		display: inline-flex;
		align-items: center;
		gap: 6px;
		color: var(--mf-pine);
		font: 600 0.9375rem var(--mf-font-body);
		cursor: pointer;
	}

	.comment-field {
		width: 100%;
		display: flex;
		flex-direction: column;
		gap: 6px;
		text-align: left;
	}

	.comment-field label {
		font-size: 0.875rem;
		font-weight: 600;
	}

	.comment-field textarea {
		box-sizing: border-box;
		width: 100%;
		border: 1.5px solid var(--mf-field);
		border-radius: 12px;
		padding: 10px 14px;
		font: 0.9375rem/21px var(--mf-font-body);
		background: var(--mf-card);
		resize: none;
	}

	.counter {
		margin: 0;
		align-self: flex-end;
		font-size: 0.75rem;
		color: var(--mf-muted);
	}

	.saved-comment {
		width: 100%;
		box-sizing: border-box;
		padding: 10px 14px 12px;
		border-radius: 14px;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		text-align: left;
	}

	.saved-comment-head {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 8px;
		font-size: 0.8125rem;
		font-weight: 600;
		color: var(--mf-muted);
	}

	.saved-comment-head button {
		min-height: 44px;
		padding: 0 4px;
		border: none;
		background: none;
		color: var(--mf-pine);
		font: 600 0.875rem var(--mf-font-body);
		cursor: pointer;
	}

	.saved-comment p {
		margin: 0;
		font-size: 0.9375rem;
		line-height: 21px;
		overflow-wrap: anywhere;
	}

	.results-button {
		width: 100%;
		min-height: 48px;
		margin-top: 2px;
		box-sizing: border-box;
		border-radius: 12px;
		border: 1.5px solid var(--mf-pine);
		background: var(--mf-card);
		color: var(--mf-pine);
		font: 600 0.9375rem var(--mf-font-body);
		display: flex;
		align-items: center;
		justify-content: center;
		gap: 8px;
		cursor: pointer;
	}
</style>
