<script lang="ts">
	import { onDestroy, onMount, tick } from 'svelte';
	import type { AvailabilityStatus } from '$lib/supabase';
	import {
		FLY_MS, FLY_REDUCED_MS, calendarHeading, cardLabel, dragProgress, leadingAnswer, spokenTime, swipeAnswer,
		type CardCalendar, type OptionCard
	} from '$lib/swipe-poll';

	let {
		cards,
		total,
		onanswer,
		onskip
	}: {
		/** The stack, top card first. */
		cards: { card: OptionCard; calendar: CardCalendar }[];
		total: number;
		/** Called once the answered card has left. */
		onanswer: (id: string, status: AvailabilityStatus) => void;
		onskip: () => void;
	} = $props();

	let dx = $state(0);
	let dy = $state(0);
	let dragging = $state(false);
	let flying = $state<AvailabilityStatus | null>(null);
	// One frame without transitions after a card leaves, so the next card is simply there.
	let settling = $state(false);
	let reducedMotion = $state(false);
	let start: { x: number; y: number; pointer: number } | null = null;
	let flyTimer: ReturnType<typeof setTimeout> | undefined;
	let topCard: HTMLElement | undefined = $state();

	onMount(() => {
		const query = matchMedia('(prefers-reduced-motion: reduce)');
		reducedMotion = query.matches;
		const change = () => { reducedMotion = query.matches; };
		query.addEventListener('change', change);
		return () => query.removeEventListener('change', change);
	});

	onDestroy(() => clearTimeout(flyTimer));

	const visible = $derived(cards.slice(0, 3));
	const top = $derived(visible[0]);
	const lead = $derived(flying ?? leadingAnswer(dx, dy));
	const progress = $derived(flying ? { stamp: 1, tint: 0.12, promote: 1 } : dragProgress(dx, dy));

	export function focusTop() {
		topCard?.focus();
	}

	/** Plays the answer's fly-off, then reports it. Taps and drags on a leaving card are ignored. */
	export function fling(status: AvailabilityStatus) {
		if (flying || !top) return;
		const id = top.card.id;
		dragging = false;
		start = null;
		flying = status;
		clearTimeout(flyTimer);
		flyTimer = setTimeout(async () => {
			settling = true;
			flying = null;
			dx = 0;
			dy = 0;
			onanswer(id, status);
			requestAnimationFrame(() => requestAnimationFrame(() => { settling = false; }));
			await tick();
			focusTop();
		}, reducedMotion ? FLY_REDUCED_MS : FLY_MS);
	}

	export function settleWithoutAnimation() {
		settling = true;
		dx = 0;
		dy = 0;
		requestAnimationFrame(() => requestAnimationFrame(() => { settling = false; }));
	}

	function pointerdown(event: PointerEvent) {
		if (flying || start) return;
		(event.currentTarget as HTMLElement).setPointerCapture?.(event.pointerId);
		start = { x: event.clientX, y: event.clientY, pointer: event.pointerId };
		dragging = true;
		dx = 0;
		dy = 0;
	}

	function pointermove(event: PointerEvent) {
		if (!start || event.pointerId !== start.pointer) return;
		dx = event.clientX - start.x;
		dy = event.clientY - start.y;
	}

	function pointerup(event: PointerEvent) {
		if (!start || event.pointerId !== start.pointer) return;
		start = null;
		const answer = event.type === 'pointercancel' ? null : swipeAnswer(dx, dy);
		if (answer) {
			fling(answer);
		} else {
			dragging = false;
			dx = 0;
			dy = 0;
		}
	}

	// Arrow keys answer the focused card; they are heard on the card only, never the page.
	function keydown(event: KeyboardEvent) {
		const answer = ({ ArrowRight: 'available', ArrowLeft: 'unavailable', ArrowUp: 'maybe' } as const)[event.key as string];
		if (!answer) return;
		event.preventDefault();
		fling(answer);
	}

	function topTransform() {
		if (flying && reducedMotion) return `translate(${dx}px, ${dy}px)`;
		if (flying === 'available') return `translate(560px, ${dy}px) rotate(28deg)`;
		if (flying === 'unavailable') return `translate(-560px, ${dy}px) rotate(-28deg)`;
		if (flying === 'maybe') return `translate(${dx}px, -900px)`;
		return reducedMotion ? `translate(${dx}px, ${dy}px)` : `translate(${dx}px, ${dy}px) rotate(${(dx / 18).toFixed(2)}deg)`;
	}

	function topTransition() {
		if (dragging || settling) return 'none';
		if (flying) return reducedMotion ? `opacity ${FLY_REDUCED_MS}ms ease` : `transform ${FLY_MS}ms ease-in`;
		return reducedMotion ? 'transform 320ms cubic-bezier(.2,.9,.3,1)' : 'transform 320ms cubic-bezier(.2,.9,.3,1.15)';
	}

	// Each card behind sits 14px lower and 5% smaller, and moves up as the top card travels.
	function behindTransform(depth: number) {
		const offset = depth - progress.promote;
		const y = `translateY(${(offset * 14).toFixed(1)}px)`;
		return reducedMotion ? y : `${y} scale(${(1 - offset * 0.05).toFixed(3)})`;
	}

	const stamps: { status: AvailabilityStatus; text: string }[] = [
		{ status: 'available', text: 'AVAILABLE' },
		{ status: 'unavailable', text: 'UNAVAILABLE' },
		{ status: 'maybe', text: 'MAYBE' }
	];

	const actions: { status: AvailabilityStatus; label: string; icon: string }[] = [
		{ status: 'unavailable', label: 'Unavailable', icon: 'M6.5 6.5l11 11M17.5 6.5l-11 11' },
		{ status: 'maybe', label: 'Maybe', icon: 'M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.6.3-1 .8-1 1.5v.7M12 17.5v.1' },
		{ status: 'available', label: 'Available', icon: 'M5 12.5l4.5 4.5L19 7.5' }
	];
</script>

<div class="gesture-key" aria-hidden="true">
	<span><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M19 12H5M11 6l-6 6 6 6" /></svg>Unavailable</span>
	<span><svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M12 19V5M6 11l6-6 6 6" /></svg>Maybe</span>
	<span>Available<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"><path d="M5 12h14M13 6l6 6-6 6" /></svg></span>
</div>

<div class="stack">
	<!-- Drawn back to front, so the top card is last and on top. -->
	{#each [...visible].reverse() as entry, index (entry.card.id)}
		{@const depth = visible.length - 1 - index}
		{@const isTop = depth === 0}
		{#if isTop}
			<!-- The card is a focusable group, as the handover asks: arrow keys answer it while it has focus. -->
			<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
			<div
				bind:this={topCard}
				class="card top"
				class:dragging
				role="group"
				aria-roledescription="time option"
				aria-label={cardLabel(entry.card, entry.calendar)}
				tabindex="0"
				style:transform={topTransform()}
				style:transition={topTransition()}
				style:opacity={flying && reducedMotion ? 0 : 1}
				onpointerdown={pointerdown}
				onpointermove={pointermove}
				onpointerup={pointerup}
				onpointercancel={pointerup}
				onkeydown={keydown}
			>
				<div class="tint {lead ?? ''}" aria-hidden="true" style:opacity={lead ? progress.tint : 0}></div>
				{#each stamps as stamp (stamp.status)}
					<div class="stamp-row" aria-hidden="true" style:opacity={lead === stamp.status ? progress.stamp : 0}>
						<span class="stamp {stamp.status}">{stamp.text}</span>
					</div>
				{/each}
				{@render cardBody(entry.card, entry.calendar)}
			</div>
		{:else}
			<div
				class="card behind"
				aria-hidden="true"
				style:transform={behindTransform(depth)}
				style:transition={dragging || settling ? 'none' : 'transform 260ms ease'}
			>
				{@render cardBody(entry.card, entry.calendar)}
			</div>
		{/if}
	{/each}
</div>

<div class="actions">
	<div class="answer-buttons">
		{#each actions as action (action.status)}
			<div class="answer">
				<button
					class="round {action.status}"
					aria-label="{action.label} for {top ? `${top.card.long}, ${spokenTime(top.card.time)}` : ''}"
					onclick={() => fling(action.status)}
				>
					<svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={action.icon} /></svg>
				</button>
				<span class="caption" aria-hidden="true">{action.label}</span>
			</div>
		{/each}
	</div>
	<button class="skip" onclick={() => { if (!flying) onskip(); }}>Skip for now</button>
</div>

{#snippet cardBody(card: OptionCard, calendar: CardCalendar)}
	<div class="card-content">
		<span class="weekday">{card.weekday}</span>
		<span class="date">{card.date}</span>
		<span class="time">{card.time}</span>
		<span class="length">{card.length}</span>
		{#if calendar.kind !== 'hidden'}
			<div class="divider"></div>
			<span class="calendar-heading" class:warn={calendar.kind === 'busy'}>{calendarHeading(calendar)}</span>
			<div class="calendar-rows">
				{#if calendar.kind === 'free'}
					<div class="calendar-row free">
						<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M5 12.5l4.5 4.5L19 7.5" /></svg>
						<div><div class="row-title">You're free</div><div class="row-detail">Nothing on your calendars then</div></div>
					</div>
				{:else if calendar.kind === 'busy'}
					{#each calendar.rows as row, index (index)}
						<div class="calendar-row busy">
							<svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="3.5" y="5" width="17" height="15" rx="3" /><path d="M3.5 10h17M8 3v4M16 3v4" /></svg>
							<div class="row-text"><div class="row-title">{row.title}</div><div class="row-detail">{row.source}</div></div>
						</div>
					{/each}
				{:else if calendar.kind === 'loading'}
					<div class="calendar-row shimmer" aria-label="Checking your calendar"></div>
				{:else}
					<p class="calendar-failed">Couldn't check your calendar</p>
				{/if}
			</div>
		{/if}
		<span class="position">Option {card.position} of {total}</span>
	</div>
{/snippet}

<style>
	.gesture-key {
		display: flex;
		justify-content: space-between;
		font-size: 0.75rem;
		line-height: 16px;
		font-weight: 600;
		color: var(--mf-muted);
	}

	.gesture-key span {
		display: flex;
		align-items: center;
		gap: 4px;
	}

	.stack {
		position: relative;
		height: 480px;
		margin: 4px 4px 0;
	}

	.card {
		position: absolute;
		inset: 0 0 28px;
		box-sizing: border-box;
		border-radius: 24px;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		box-shadow: 0 2px 8px rgba(28, 35, 33, 0.06);
		transform-origin: 50% 85%;
		overflow: hidden;
		user-select: none;
		-webkit-user-select: none;
	}

	.card.top {
		box-shadow: 0 14px 34px rgba(28, 35, 33, 0.16);
		touch-action: none;
		cursor: grab;
	}

	.card.top.dragging {
		cursor: grabbing;
	}

	/* The card itself has rounded corners, so the focus ring follows them inside the border. */
	.card.top:focus-visible {
		outline: 2px solid var(--mf-pine);
		outline-offset: 2px;
	}

	/*
	 * touch-action stops at the nearest scroll container, so the scrolling content needs its own:
	 * without it a touch drag on the card pans the page and cancels the swipe.
	 */
	.card.top .card-content {
		touch-action: none;
	}

	/* At large text the content scrolls inside the card, by wheel or keyboard; touch drags swipe. */
	.card-content {
		position: relative;
		height: 100%;
		box-sizing: border-box;
		padding: 24px;
		display: flex;
		flex-direction: column;
		overflow-y: auto;
		scrollbar-width: none;
	}

	.tint {
		position: absolute;
		inset: 0;
		pointer-events: none;
		background: var(--mf-unavailable);
	}

	.tint.available { background: var(--mf-yes); }
	.tint.maybe { background: var(--mf-maybe); }

	.stamp-row {
		position: absolute;
		left: 0;
		right: 0;
		bottom: 60px;
		z-index: 1;
		display: flex;
		justify-content: center;
		pointer-events: none;
	}

	.stamp {
		padding: 4px 12px;
		border: 3px solid;
		border-radius: 10px;
		background: var(--mf-card);
		font: 800 1.5rem/30px var(--mf-font-display);
		letter-spacing: 0.04em;
	}

	.stamp.available { color: var(--mf-yes); border-color: var(--mf-yes); transform: rotate(-8deg); }
	.stamp.unavailable { color: var(--mf-unavailable-ink); border-color: var(--mf-unavailable-ink); transform: rotate(8deg); }
	.stamp.maybe { color: var(--mf-maybe-ink); border-color: var(--mf-maybe-ink); transform: rotate(-4deg); }

	.weekday {
		font-size: 0.8125rem;
		line-height: 18px;
		font-weight: 600;
		letter-spacing: 0.08em;
		text-transform: uppercase;
		color: var(--mf-muted);
	}

	.date {
		margin-top: 2px;
		font: 800 3.25rem/1.1 var(--mf-font-display);
		letter-spacing: -0.03em;
	}

	.time {
		margin-top: 4px;
		font-size: 1.25rem;
		line-height: 28px;
		font-weight: 600;
	}

	.length {
		font-size: 0.875rem;
		line-height: 20px;
		color: var(--mf-muted);
	}

	.divider {
		flex: none;
		height: 1px;
		background: var(--mf-line);
		margin: 20px 0 14px;
	}

	.calendar-heading {
		font-size: 0.75rem;
		line-height: 16px;
		font-weight: 600;
		letter-spacing: 0.06em;
		text-transform: uppercase;
		color: var(--mf-muted);
	}

	.calendar-heading.warn {
		color: var(--mf-warn-ink);
	}

	.calendar-rows {
		margin-top: 10px;
		display: flex;
		flex-direction: column;
		gap: 8px;
	}

	.calendar-row {
		flex: none;
		padding: 12px 14px;
		border-radius: 14px;
		display: flex;
		align-items: center;
		gap: 10px;
	}

	.calendar-row.free {
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
	}

	.calendar-row.busy {
		background: var(--mf-warn-bg);
		color: var(--mf-warn-ink);
	}

	.row-text {
		min-width: 0;
	}

	.row-title {
		font-size: 0.9375rem;
		line-height: 20px;
		font-weight: 600;
	}

	.row-detail {
		font-size: 0.8125rem;
		line-height: 18px;
	}

	.calendar-row.shimmer {
		height: 64px;
		box-sizing: border-box;
		background: linear-gradient(90deg, var(--mf-sunken) 25%, var(--mf-line) 50%, var(--mf-sunken) 75%);
		background-size: 200% 100%;
		animation: shimmer 1.4s linear infinite;
	}

	@keyframes shimmer {
		from { background-position: 200% 0; }
		to { background-position: -200% 0; }
	}

	@media (prefers-reduced-motion: reduce) {
		.calendar-row.shimmer { animation: none; }
	}

	.calendar-failed {
		margin: 0;
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.position {
		margin-top: auto;
		padding-top: 12px;
		font-size: 0.8125rem;
		line-height: 18px;
		color: var(--mf-muted);
	}

	.actions {
		display: flex;
		flex-direction: column;
		align-items: center;
		gap: 4px;
	}

	.answer-buttons {
		display: flex;
		justify-content: center;
		gap: 32px;
	}

	.answer {
		display: flex;
		flex-direction: column;
		align-items: center;
		gap: 6px;
	}

	.round {
		width: 60px;
		height: 60px;
		border-radius: 999px;
		border: 1.5px solid var(--mf-field);
		background: var(--mf-card);
		display: flex;
		align-items: center;
		justify-content: center;
		cursor: pointer;
		box-shadow: 0 2px 6px rgba(28, 35, 33, 0.08);
	}

	.round.unavailable { color: var(--mf-unavailable-ink); }
	.round.maybe { color: var(--mf-maybe-ink); border-color: var(--mf-maybe); }
	.round.available { color: var(--mf-yes); border-color: var(--mf-yes); }

	.caption {
		font-size: 0.75rem;
		line-height: 16px;
		font-weight: 600;
		color: var(--mf-muted);
	}

	.skip {
		min-height: 44px;
		padding: 0 16px;
		border: none;
		background: none;
		color: var(--mf-pine);
		font: 600 0.9375rem var(--mf-font-body);
		cursor: pointer;
	}
</style>
