<script lang="ts">
	import { onMount, onDestroy, tick } from 'svelte';
	import type { Snapshot } from './$types';
	import EditPoll from '$lib/components/EditPoll.svelte';
	import TimeOptionRow from '$lib/components/TimeOptionRow.svelte';
	import PollParticipants from '$lib/components/PollParticipants.svelte';
	import PollResults from '$lib/components/PollResults.svelte';
	import PollShare from '$lib/components/PollShare.svelte';
	import FinalDay from '$lib/components/FinalDay.svelte';
	import type { Poll } from '$lib/supabase';
	import { page } from '$app/stores';
	import { goto } from '$app/navigation';
	import { user, profile } from '$lib/stores/auth';
	import { conflictWindow, conflictWindowLabel, conflictWindowPhrase } from '$lib/conflict-window';
	import { sessionIdentity } from '$lib/session-scope';
	import {
		currentPoll,
		pollRequiresMembership,
		currentPollTimeOptions,
		currentPollParticipants,
		currentPollResponses,
		currentGuest,
		currentAvailability,
		availabilityLoadError,
		pollRefreshError,
		guestNotice,
		pollsLoading,
		ownPollDetail,
		updatePollStatus,
		setSelectedFinalDate,
		joinPoll,
		leavePoll,
		saveAvailability,
		loadAvailability
	} from '$lib/stores/polls';
	import { calendarEnabled, calendarConflicts, calendarUnchecked, calendarCoverage, calendarLoading, calendarStatusError, checkCalendarConflicts } from '$lib/stores/calendar';
	import type { AvailabilityStatus } from '$lib/supabase';
	import { createAvailabilityEditor } from '$lib/availability-editor';
	import { rankTimeOptions, responseSummaries } from '$lib/response-summary';
	import { answeredLabel, participantName, waitingLine, yesNamesByOption } from '$lib/poll-results';
	import { createPollPageSession } from '$lib/poll-page-session';
	import { generateICS, downloadICS, generateGoogleCalendarUrl } from '$lib/calendar-utils';
	import { joinFailureMessage } from '$lib/join-by-code';
	import { pollLink } from '$lib/poll-flow';
	import { allDayDate, calendarDate, currentZone, formatCalendarDate } from '$lib/date-time';
	import { optionDateLabel, optionTimeLabel } from '$lib/time-option-labels';

	// Native share links use uppercase UUIDs; Postgres returns lowercase UUID strings.
	const pollId = $derived(($page.params.id as string).toLowerCase());

	let isCreator = $derived($currentPoll?.creator_id === $user?.id);
	// Signed-out guests are identified by the participant id stored with their capability.
	let myParticipant = $derived(
		$user
			? $currentPollParticipants.find((p) => p.user_id === $user?.id)
			: $currentPollParticipants.find((p) => p.id === $currentGuest?.participantId)
	);

	// For anonymous users joining
	let anonymousName = $state('');
	let editingPoll = $state<Poll | null>(null);
	let joiningPoll = $state(false);
	let joinError = $state('');
	let leavingPoll = $state(false);
	let leaveError = $state('');

	let detail: ReturnType<typeof ownPollDetail> | undefined;
	const pageSession = createPollPageSession();
	const editor = createAvailabilityEditor({ save: saveAvailability, load: loadAvailability });
	const localResponses = $derived($editor.responses);
	const localComment = $derived($editor.comment);
	const savingResponses = $derived($editor.saving);
	let commentError = $state('');
	let now = $state(Date.now());
	let clockTimer: ReturnType<typeof setInterval>;
	let mounted = $state(false);
	const closesAt = $derived($currentPoll?.closes_at ? Date.parse($currentPoll.closes_at) : null);
	const pollAcceptsResponses = $derived($currentPoll?.status === 'active' && (closesAt === null || closesAt > now));
	const canRespond = $derived(!!myParticipant && pollAcceptsResponses && !!$editor.snapshot && !$availabilityLoadError && !$pollRefreshError);

	const MAX_COMMENT_LENGTH = 500;

	let linkStatus = $state('');
	let shareDialog: HTMLDialogElement | undefined = $state();
	// The share card, and the QR code it draws, load only once someone opens Share.
	let shareOpen = $state(false);

	// Final date selection
	let selectingFinalDate = $state(false);
	// The host reopened the results to pick another day.
	let changingDay = $state(false);

	// Someone who can answer starts on their answers; everyone else starts on the results.
	type PollTab = 'answers' | 'results';
	let chosenTab = $state<PollTab | null>(null);
	const tab = $derived<PollTab>(chosenTab ?? (myParticipant && pollAcceptsResponses ? 'answers' : 'results'));

	// Each option's answers counted against the whole roster; null until responses load.
	const summaries = $derived(responseSummaries($currentPollTimeOptions, $currentPollParticipants, $currentPollResponses));
	const sortedTimeOptions = $derived(rankTimeOptions($currentPollTimeOptions, summaries));
	const dayPicked = $derived(!!($currentPoll?.selected_start_time && $currentPoll.selected_end_time));
	// The host picks the day, or another, while the poll is open or closed.
	const hostCanPick = $derived(isCreator && ($currentPoll?.status === 'active' || $currentPoll?.status === 'closed'));
	const canPick = $derived(hostCanPick && (!dayPicked || changingDay));
	// Nudging people to answer only helps while the poll still takes answers.
	const waiting = $derived(pollAcceptsResponses ? waitingLine($currentPollParticipants) : null);

	// Who said yes to each option, for the faces on the best day.
	const yesNames = $derived(yesNamesByOption($currentPollParticipants, $currentPollResponses ?? []));

	// The tab and a day change survive a visit to an option's responses and back.
	export const snapshot: Snapshot<{ tab: PollTab | null; changingDay: boolean }> = {
		capture: () => ({ tab: chosenTab, changingDay }),
		restore: value => {
			chosenTab = value.tab;
			changingDay = value.changingDay;
		}
	};

	// "You host · Dana's house · 7 of 9 answered · closes Fri, Jan 9".
	const metaLine = $derived.by(() => {
		const poll = $currentPoll;
		if (!poll) return '';
		const host = $currentPollParticipants.find(participant => participant.user_id === poll.creator_id);
		// Once a day is picked or the poll is closed, the deadline no longer matters.
		const closes = closesAt !== null && poll.status === 'active' ? closesAt : null;
		// A due date's deadline is the start of the next day, so name the day its last moment falls on.
		const closesLabel = closes === null ? null
			: formatCalendarDate(calendarDate(new Date(closes - 1000), poll.timezone), { weekday: 'short', month: 'short', day: 'numeric' });
		return [
			isCreator ? 'You host' : host ? `Hosted by ${participantName(host)}` : null,
			poll.location,
			$currentPollParticipants.length > 0 ? answeredLabel($currentPollParticipants) : null,
			closes !== null ? `${closes <= now ? 'closed' : 'closes'} ${closesLabel}` : null
		].filter(Boolean).join(' · ');
	});
	const closingSoon = $derived($currentPoll?.status === 'active' && closesAt !== null
		&& closesAt > now && closesAt - now < 24 * 60 * 60 * 1000);

	onMount(() => {
		detail = ownPollDetail();
		let account: string | null | undefined;
		const stop = user.subscribe(value => {
			if (account === (value?.id ?? null)) return;
			account = value?.id ?? null;
			editor.setOwner(value?.id ?? null);
			pageSession.invalidate();
			joiningPoll = false; joinError = ''; anonymousName = ''; commentError = '';
			leavingPoll = false; leaveError = '';
			selectingFinalDate = false; changingDay = false; chosenTab = null; editingPoll = null;
		});
		mounted = true;
		clockTimer = setInterval(() => { now = Date.now(); }, 1000);
		return stop;
	});

	onDestroy(() => {
		pageSession.invalidate();
		clearInterval(clockTimer);
		editor.invalidate();
		detail?.dispose();
	});

	$effect(() => {
		const identity = $sessionIdentity.generation;
		if (mounted && pollId) {
			pageSession.activate();
			editingPoll = null;
			chosenTab = null;
			changingDay = false;
			joiningPoll = false;
			joinError = '';
			leavingPoll = false;
			leaveError = '';
			void detail?.load(pollId);
		}
	});

	// The editor ignores refreshes while dirty, so background refreshes cannot replace a draft.
	$effect(() => {
		editor.setOwner($user?.id ?? ($currentGuest ? `guest:${$currentGuest.participantId}` : null));
		editor.initialize($currentAvailability);
	});

	// The account's conflict window; a change from another device rechecks when the profile reloads.
	const windowMinutes = $derived(conflictWindow($profile?.conflict_window_minutes));
	// The window never widens all-day options, so the caption names it only for a poll with timed ones.
	const captionWindow = $derived($currentPollTimeOptions.some(option => !option.is_all_day) ? windowMinutes : 0);

	// Check for calendar conflicts when poll loads and calendar is enabled
	$effect(() => {
		if ($calendarEnabled && $currentPollTimeOptions.length > 0) {
			(async () => {
				await checkCalendarConflicts($currentPollTimeOptions, windowMinutes);
			})();
		}
	});

	// Calendar suggestions are edits, never server-confirmed responses.
	$effect(() => {
		if ($calendarConflicts.size > 0 && myParticipant && canRespond && !savingResponses) {
			for (const conflictId of $calendarConflicts) {
				if (!localResponses[conflictId]) editor.setResponse(conflictId, 'unavailable');
			}
		}
	});

	// All-day options are calendar dates in the poll's zone; timed options are
	// instants shown in the viewer's zone.
	function formatOptionDate(option: { start_time: string; is_all_day: boolean }, options: Intl.DateTimeFormatOptions) {
		return option.is_all_day && $currentPoll
			? formatCalendarDate(allDayDate(option, $currentPoll.timezone), options)
			: new Date(option.start_time).toLocaleDateString('en-US', options);
	}

	// Finalization copies the chosen option's interval onto the poll.
	const sameInstant = (a: string | null | undefined, b: string) => !!a && new Date(a).getTime() === new Date(b).getTime();
	const selectedOption = $derived($currentPollTimeOptions.find(option =>
		sameInstant($currentPoll?.selected_start_time, option.start_time) && sameInstant($currentPoll?.selected_end_time, option.end_time)));

	async function handleJoinPoll() {
		if (!$user && !anonymousName.trim()) {
			joinError = 'Please enter your name';
			return;
		}

		const sessionIsCurrent = pageSession.capture();
		const joinedPollId = pollId;
		const joinedUserId = $user?.id;
		const isCurrent = () => sessionIsCurrent() && pollId === joinedPollId && $user?.id === joinedUserId;
		joiningPoll = true;
		joinError = '';

		try {
			await pageSession.joinAndReload(
				() => joinPoll(joinedPollId, anonymousName.trim() || undefined),
				() => isCurrent() ? (detail?.load(joinedPollId) ?? Promise.resolve()) : Promise.resolve()
			);
		} catch (err) {
			if (isCurrent()) joinError = joinFailureMessage(err, !joinedUserId);
		} finally {
			if (isCurrent()) joiningPoll = false;
		}
	}

	// Only open polls can be left. A member who does not own the poll returns to
	// their list, which no longer shows it; an owner or guest stays on the page,
	// which offers a rejoin.
	async function handleLeavePoll() {
		if (!myParticipant) return;
		if (!confirm('Leave this poll? Your availability and comment will be removed. This cannot be undone.')) return;
		const sessionIsCurrent = pageSession.capture();
		const leftPollId = pollId;
		const participantId = myParticipant.id;
		// A guest's editor changes owner as soon as the capability is dropped, so capture its draft first.
		const forgetDraft = editor.recoveryToForget();
		const leftUserId = $user?.id;
		const ownsPoll = isCreator;
		const isCurrent = () => sessionIsCurrent() && pollId === leftPollId && $user?.id === leftUserId;
		leavingPoll = true;
		leaveError = '';
		try {
			await leavePoll(leftPollId, participantId);
			forgetDraft();
			if (!isCurrent()) return;
			editor.discard();
			if (leftUserId && !ownsPoll) await goto('/polls');
			else await detail?.load(leftPollId);
		} catch (err) {
			if (isCurrent()) leaveError = err instanceof Error ? err.message : 'We could not confirm that you left this poll. Please retry.';
		} finally {
			if (isCurrent()) leavingPoll = false;
		}
	}

	function setResponse(timeOptionId: string, status: AvailabilityStatus) {
		editor.setResponse(timeOptionId, status);
	}

	function validateComment(value: string) {
		if (value.length > MAX_COMMENT_LENGTH) {
			commentError = `Comment must be ${MAX_COMMENT_LENGTH} characters or less`;
			return false;
		}
		commentError = '';
		return true;
	}

	function handleCommentChange(value: string) {
		editor.setComment(value);
		validateComment(value);
	}

	async function saveResponses() {
		if (!canRespond || !validateComment(localComment)) return;
		await editor.save();
	}

	async function closePoll() {
		if (confirm('Are you sure you want to close this poll? Once closed, participants will no longer be able to submit or modify their availability.')) {
			await updatePollStatus(pollId, 'closed');
		}
	}

	// Code links include a title preview before joining; UUID links also offer a join action.
	const shareLink = $derived(
		typeof window !== 'undefined' && $currentPoll ? pollLink(window.location.origin, $currentPoll.share_code) : ''
	);

	function openShare() {
		shareOpen = true;
		shareDialog?.showModal();
	}

	// Leaving the results also leaves a day change, so the "It's set" card comes back.
	function selectTab(next: PollTab) {
		chosenTab = next;
		if (next === 'answers') changingDay = false;
	}

	function showResponses(option: { id: string }) {
		goto(`/polls/${pollId}/times/${option.id}`);
	}

	async function copyShareLink() {
		try {
			await navigator.clipboard.writeText(shareLink);
			linkStatus = 'Link copied.';
		} catch {
			linkStatus = 'Copying is not available here. Open Share to copy the link.';
		}
	}

	// Arrow keys move between the two tabs, as in any tab list.
	function tabKeydown(event: KeyboardEvent) {
		if (event.key !== 'ArrowLeft' && event.key !== 'ArrowRight') return;
		event.preventDefault();
		selectTab(tab === 'answers' ? 'results' : 'answers');
		document.getElementById(`tab-${tab}`)?.focus();
	}

	// The button that started the change goes away with the card, so focus moves to the results.
	async function changeDay() {
		changingDay = true;
		chosenTab = 'results';
		await tick();
		document.getElementById('tab-results')?.focus();
	}

	async function keepDay() {
		changingDay = false;
		await tick();
		document.getElementById('change-day')?.focus();
	}

	// The day picked, for the "It's set" card: the date tile, the long date, and the time and place.
	const finalDay = $derived.by(() => {
		const poll = $currentPoll;
		if (!dayPicked || !poll?.selected_start_time || !poll.selected_end_time) return null;
		const option = { start_time: poll.selected_start_time, end_time: poll.selected_end_time, is_all_day: selectedOption?.is_all_day ?? false };
		const time = optionTimeLabel(option, currentZone());
		const year = formatOptionDate(option, { year: 'numeric' });
		const otherYear = year !== String(new Date(now).getFullYear());
		return {
			month: formatOptionDate(option, { month: 'short' }).toUpperCase(),
			day: formatOptionDate(option, { day: 'numeric' }),
			dateLabel: formatOptionDate(option, { weekday: 'long', month: 'long', day: 'numeric', ...(otherYear ? { year: 'numeric' } : {}) }),
			detail: [time, poll.location].filter(Boolean).join(' · ')
		};
	});

	async function selectFinalDate(timeOption: typeof $currentPollTimeOptions[0]) {
		// "Sat, Dec 5, 7–8:30 PM", as the results row the host tapped shows it.
		const zone = currentZone();
		const date = optionDateLabel(timeOption, $currentPoll?.timezone ?? zone, new Date(now), zone);
		const label = timeOption.is_all_day ? date : `${date}, ${optionTimeLabel(timeOption, zone)}`;
		const effect = $currentPoll?.status === 'active' ? 'This closes the poll to new answers.' : 'Everyone in the poll sees the new day.';
		if (!confirm(`Pick ${label}? ${effect}`)) {
			return;
		}

		const isCurrent = pageSession.capture();
		selectingFinalDate = true;
		try {
			await setSelectedFinalDate(pollId, timeOption.id);
			if (isCurrent()) changingDay = false;
		} catch (err) {
			if (isCurrent()) alert('The day could not be picked. Try again.');
		} finally {
			if (isCurrent()) selectingFinalDate = false;
		}
	}

	function addToCalendarICS() {
		if (!$currentPoll?.selected_start_time || !$currentPoll.selected_end_time) return;

		const icsContent = generateICS({
			title: $currentPoll.title,
			description: $currentPoll.description || undefined,
			location: $currentPoll.location || undefined,
			startTime: $currentPoll.selected_start_time,
			endTime: $currentPoll.selected_end_time,
			isAllDay: selectedOption?.is_all_day ?? false,
			timezone: $currentPoll.timezone
		});

		const filename = `${$currentPoll.title.replace(/[^a-z0-9]/gi, '_').toLowerCase()}.ics`;
		downloadICS(icsContent, filename);
	}

	function addToGoogleCalendar() {
		if (!$currentPoll?.selected_start_time || !$currentPoll.selected_end_time) return;

		const url = generateGoogleCalendarUrl({
			title: $currentPoll.title,
			description: $currentPoll.description || undefined,
			location: $currentPoll.location || undefined,
			startTime: $currentPoll.selected_start_time,
			endTime: $currentPoll.selected_end_time,
			isAllDay: selectedOption?.is_all_day ?? false,
			timezone: $currentPoll.timezone
		});

		window.open(url, '_blank');
	}
</script>

{#snippet joinPrompt()}
	<div class="join-prompt">
		<p>Join this poll to submit your availability</p>
		{#if !$user}
			<div class="anonymous-join">
				<input
					type="text"
					bind:value={anonymousName}
					placeholder="Enter your name"
					disabled={joiningPoll}
				/>
			</div>
		{/if}
		{#if joinError}
			<p class="error">{joinError}</p>
		{/if}
		<button class="btn primary" onclick={handleJoinPoll} disabled={joiningPoll}>
			{joiningPoll ? 'Joining...' : 'Join Poll'}
		</button>
	</div>
{/snippet}

<div class="poll-detail" class:has-save-bar={canRespond && tab === 'answers'}>
	{#if $calendarStatusError}
		<p role="status">{$calendarStatusError}</p>
		{#if $calendarUnchecked.size > 0}
			<button class="btn secondary" disabled={$calendarLoading} onclick={() => checkCalendarConflicts($currentPollTimeOptions, windowMinutes)}>Retry calendar check</button>
		{/if}
	{:else if $calendarEnabled && $calendarCoverage}
		<p class="calendar-coverage">Checked Google Calendar ({$calendarCoverage}){conflictWindowPhrase(captionWindow)}.</p>
	{/if}
	{#if $guestNotice}
		<p class="guest-notice" role="status">{$guestNotice}</p>
	{/if}
	{#if $pollsLoading && !$currentPoll}
		<div class="loading">Loading poll...</div>
	{:else if !$currentPoll && ($pollRequiresMembership || joiningPoll)}
		<h1>Join poll</h1>
		{@render joinPrompt()}
	{:else if !$currentPoll}
		<div class="not-found">
			<h1>Poll not found</h1>
			<a href="/polls">Back to your polls</a>
		</div>
	{:else}
		{#if $pollRefreshError}
			<p class="error" role="alert">{$pollRefreshError}</p>
			<button class="btn secondary" onclick={() => detail?.refresh()}>Retry refreshing poll</button>
		{/if}
		<header>
			<div class="top-bar">
				<a href="/polls" class="back-link">
					<svg width="14" height="14" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" aria-hidden="true"><path d="M15 5l-7 7 7 7" /></svg>
					Your polls
				</a>
				<div class="header-actions">
					<!-- A picked day closes the poll, and a closed poll's link opens only for people already in it. -->
					{#if $currentPoll.status === 'active'}
						<button class="btn quiet" onclick={openShare}>Share</button>
					{/if}
					{#if isCreator}
						<button class="btn quiet edit-poll" onclick={() => { editingPoll = $currentPoll; }} disabled={savingResponses || joiningPoll || selectingFinalDate}>Edit poll</button>
					{/if}
				</div>
			</div>
			<h1>{$currentPoll.title}</h1>
			<p class="meta">
				{metaLine}
				{#if $currentPoll.status !== 'active' && !dayPicked}
					<span class="status-badge status-{$currentPoll.status}">{$currentPoll.status}</span>
				{:else if closingSoon}
					<span class="status-badge closing-soon">Closes soon</span>
				{/if}
			</p>
			{#if $currentPoll.description}
				<p class="description">{$currentPoll.description}</p>
			{/if}
		</header>
		{#if editingPoll && isCreator && editingPoll.id === $currentPoll.id}
			{#key `${pollId}:${$sessionIdentity.generation}`}
				<EditPoll poll={editingPoll} onClose={() => { editingPoll = null; }} />
			{/key}
		{/if}
		{#if !myParticipant && pollAcceptsResponses}
			{@render joinPrompt()}
		{/if}
		{#if finalDay && !changingDay}
			<FinalDay
				{...finalDay}
				summary={selectedOption ? summaries?.get(selectedOption.id) ?? null : null}
				onaddgoogle={addToGoogleCalendar}
				onaddics={addToCalendarICS}
				onchange={hostCanPick ? changeDay : undefined}
			/>
		{/if}

		{#if myParticipant && !pollAcceptsResponses && !dayPicked}
			<p class="closed-notice">This poll is no longer accepting responses.</p>
		{/if}

		<div class="tabs" role="tablist" aria-label="Poll views">
			<button id="tab-answers" role="tab" aria-selected={tab === 'answers'} aria-controls="panel-answers"
				tabindex={tab === 'answers' ? 0 : -1} onclick={() => selectTab('answers')} onkeydown={tabKeydown}>Your answers</button>
			<button id="tab-results" role="tab" aria-selected={tab === 'results'} aria-controls="panel-results"
				tabindex={tab === 'results' ? 0 : -1} onclick={() => selectTab('results')} onkeydown={tabKeydown}>Results</button>
		</div>

		{#if tab === 'answers'}
			<div id="panel-answers" class="panel" role="tabpanel" aria-labelledby="tab-answers">
				<h2 class="visually-hidden">Time options</h2>
				<div class="time-options-card">
					{#each $currentPollTimeOptions as option (option.id)}
						<TimeOptionRow
							{option}
							pollZone={$currentPoll.timezone}
							now={new Date(now)}
							calendarStatus={$calendarConflicts.has(option.id) ? 'busy' : $calendarUnchecked.has(option.id) ? 'unchecked' : 'free'}
							conflictWindowLabel={conflictWindowLabel(windowMinutes)}
							summary={summaries?.get(option.id) ?? null}
							showTallies={true /* No poll setting hides the tally yet. */}
							{canRespond}
							disabled={savingResponses}
							response={localResponses[option.id]?.status}
							onrespond={status => setResponse(option.id, status)}
							onshowresponses={() => showResponses(option)}
						/>
					{/each}
				</div>
				{#if $availabilityLoadError}
					<p class="error" role="alert">{$availabilityLoadError}</p>
					<button class="btn secondary" onclick={() => detail?.load(pollId)}>Retry loading responses</button>
				{/if}
				{#if $editor.error}
					<p class="error" role="alert">{$editor.error}</p>
				{/if}
				{#if $editor.saved}
					<p role="status">Responses saved.</p>
				{/if}
				{#if $editor.conflict}
					<button class="btn secondary" onclick={editor.reloadAfterConflict} disabled={savingResponses}>
						Reload saved version and keep my draft
					</button>
				{/if}
				{#if $editor.dirty && $editor.snapshot && $editor.error && !$editor.conflict}
					<details>
						<summary>Latest saved responses</summary>
						{#each $editor.snapshot.responses as response}
							{@const option = $currentPollTimeOptions.find(option => option.id === response.time_option_id)}
							<p>{option ? formatOptionDate(option, { weekday: 'short', month: 'short', day: 'numeric' }) : ''}: {response.status}</p>
						{/each}
						<p>Comment: {$editor.snapshot.comment || 'None'}</p>
					</details>
				{/if}
				{#if canRespond}
					<div class="comment-section">
						<div class="comment-header">
							<label for="participant-comment" class="comment-label">Note for the group (optional)</label>
							<span class="comment-count">{localComment.length}/{MAX_COMMENT_LENGTH}</span>
						</div>
						<textarea
							id="participant-comment"
							value={localComment}
							onchange={(e) => handleCommentChange(e.currentTarget.value)}
							oninput={(e) => handleCommentChange(e.currentTarget.value)}
							placeholder="I can bring snacks"
							rows="2"
							class="comment-textarea"
							maxlength={MAX_COMMENT_LENGTH}
							disabled={savingResponses}
						></textarea>
						{#if commentError}
							<p class="comment-error">{commentError}</p>
						{/if}
					</div>
				{/if}
			</div>
		{:else}
			<div id="panel-results" class="panel" role="tabpanel" aria-labelledby="tab-results">
				{#if changingDay && finalDay}
					<div class="changing" role="status">
						<p>Pick a new day to replace {finalDay.dateLabel}.</p>
						<button class="btn quiet" onclick={keepDay}>Keep it</button>
					</div>
				{/if}
				<h2 class="panel-heading">Best first</h2>
				<PollResults
					ranked={sortedTimeOptions}
					{summaries}
					pollZone={$currentPoll.timezone}
					now={new Date(now)}
					{yesNames}
					{canPick}
					picking={selectingFinalDate}
					onpick={selectFinalDate}
					onshowresponses={showResponses}
				/>
				{#if waiting}
					<div class="waiting">
						<p>{waiting}</p>
						<button class="btn quiet" onclick={copyShareLink}>Copy link</button>
					</div>
					<p class="link-status" role="status" aria-live="polite">{linkStatus}</p>
				{/if}
				{#if isCreator && $currentPoll.status === 'active'}
					<div class="close-poll-section">
						<button class="btn quiet" onclick={closePoll}>Close poll without picking a day</button>
					</div>
				{/if}
			</div>
		{/if}

		<PollParticipants
			participants={$currentPollParticipants}
			currentParticipantId={myParticipant?.id}
			onLeave={myParticipant && pollAcceptsResponses ? handleLeavePoll : undefined}
			leaving={leavingPoll}
			{leaveError}
		/>

		{#if canRespond && tab === 'answers'}
			{@const left = $currentPollTimeOptions.filter(option => !localResponses[option.id]).length}
			<div class="save-bar">
				<p>{left === 0 ? 'All dates answered' : `${left} ${left === 1 ? 'date' : 'dates'} left to answer`}</p>
				<button class="btn primary" onclick={saveResponses} disabled={savingResponses || $editor.conflict}>
					{savingResponses ? 'Saving...' : $editor.error ? 'Retry Save' : 'Save answers'}
				</button>
			</div>
		{/if}

		<dialog class="share-dialog" bind:this={shareDialog} aria-labelledby="share-dialog-title" onclose={() => { shareOpen = false; }}>
			<div class="share-dialog-head">
				<h2 id="share-dialog-title">Share this poll</h2>
				<form method="dialog"><button class="btn quiet">Done</button></form>
			</div>
			<p class="share-dialog-lead">Send it to the group chat. Everyone can answer with just their name.</p>
			{#if shareOpen}
				<PollShare title={$currentPoll.title} shareCode={$currentPoll.share_code} />
			{/if}
		</dialog>
	{/if}
</div>

<style>
	.poll-detail {
		max-width: 640px;
		margin: 0 auto;
		padding: 1rem 1.25rem 2rem;
		display: flex;
		flex-direction: column;
		gap: 14px;
	}

	/* Room for the save bar, so it never covers the last row. */
	.poll-detail.has-save-bar {
		padding-bottom: 7rem;
	}

	.guest-notice {
		padding: 0.75rem 1rem;
		border-radius: var(--mf-radius-field);
		background: var(--mf-warn-bg);
		color: var(--mf-ink);
		font-size: 0.875rem;
	}

	.loading,
	.not-found {
		text-align: center;
		padding: 4rem;
	}

	header {
		display: flex;
		flex-direction: column;
		gap: 6px;
	}

	.top-bar {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 8px;
		margin: 0 -8px;
	}

	.back-link {
		display: inline-flex;
		align-items: center;
		gap: 4px;
		min-height: 44px;
		padding: 0 8px;
		font-weight: 600;
		text-decoration: none;
	}

	.header-actions {
		display: flex;
		gap: 4px;
	}

	header h1 {
		margin: 0;
		font-size: 1.625rem;
		overflow-wrap: anywhere;
	}

	.meta,
	.description {
		margin: 0;
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.status-badge {
		display: inline-block;
		margin-left: 0.375rem;
		padding: 0.125rem 0.5rem;
		border-radius: 999px;
		font-size: 0.75rem;
		font-weight: 600;
		text-transform: capitalize;
	}

	.status-draft,
	.status-archived {
		background: var(--mf-sunken);
		color: var(--mf-muted);
	}

	.status-closed,
	.closing-soon {
		background: var(--mf-warn-bg);
		color: var(--mf-ink);
	}

	/* Two tabs in a sunken track; the chosen one is a raised card. */
	.tabs {
		display: flex;
		padding: 4px;
		border-radius: 12px;
		background: var(--mf-sunken);
	}

	.tabs button {
		flex: 1;
		min-height: 40px;
		border: none;
		border-radius: 9px;
		background: transparent;
		color: var(--mf-muted);
		font: 600 0.9375rem var(--mf-font-body);
		cursor: pointer;
	}

	.tabs button[aria-selected='true'] {
		background: var(--mf-card);
		color: var(--mf-ink);
		box-shadow: var(--mf-shadow);
	}

	.panel {
		display: flex;
		flex-direction: column;
		gap: 14px;
	}

	.panel-heading {
		margin: 0;
		font: 600 0.875rem var(--mf-font-body);
		color: var(--mf-muted);
	}

	.join-prompt {
		background: var(--mf-sunken);
		padding: 1rem;
		border-radius: var(--mf-radius-card);
		text-align: center;
	}

	.join-prompt p {
		margin: 0 0 0.75rem;
	}

	.anonymous-join input {
		margin-bottom: 0.75rem;
		width: 200px;
	}

	.error {
		color: var(--mf-danger);
		font-size: 0.875rem;
	}

	.calendar-coverage,
	.closed-notice {
		margin: 0;
		color: var(--mf-muted);
		font-size: 0.875rem;
	}

	.time-options-card {
		padding: 0 14px;
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
		background: var(--mf-card);
	}

	.time-options-card > :global(* + *) {
		border-top: 1px solid var(--mf-line);
	}

	.comment-section {
		display: flex;
		flex-direction: column;
		gap: 6px;
	}

	.comment-header {
		display: flex;
		justify-content: space-between;
		align-items: center;
	}

	.comment-label {
		font-size: 0.875rem;
		font-weight: 600;
	}

	.comment-count {
		font-size: 0.75rem;
		color: var(--mf-muted);
	}

	.comment-textarea {
		width: 100%;
		font-size: 0.9375rem;
		resize: vertical;
	}

	.comment-error {
		font-size: 0.8125rem;
		color: var(--mf-danger);
		margin: 0;
	}

	/* The save bar stays at the bottom of the window while the answers scroll. */
	.save-bar {
		position: fixed;
		inset: auto 0 0;
		z-index: 10;
		display: flex;
		align-items: center;
		gap: 14px;
		max-width: 640px;
		margin: 0 auto;
		padding: 12px 1.25rem calc(16px + env(safe-area-inset-bottom));
		box-sizing: border-box;
		border-top: 1px solid var(--mf-line);
		background: var(--mf-card);
	}

	@media (min-width: 680px) {
		.save-bar {
			bottom: 16px;
			padding-bottom: 12px;
			border: 1px solid var(--mf-line);
			border-radius: var(--mf-radius-card);
			box-shadow: var(--mf-shadow);
		}
	}

	.save-bar p {
		flex: 1;
		margin: 0;
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.save-bar .btn {
		min-height: 52px;
		padding: 0 26px;
	}

	.changing {
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: 8px;
		padding: 8px 8px 8px 14px;
		border-radius: var(--mf-radius-field);
		background: var(--mf-warn-bg);
	}

	.changing p {
		margin: 0;
		font-size: 0.875rem;
	}

	.waiting {
		display: flex;
		justify-content: space-between;
		align-items: center;
		gap: 8px;
	}

	.waiting p,
	.link-status {
		margin: 0;
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.link-status:empty {
		display: none;
	}

	.close-poll-section {
		display: flex;
		justify-content: center;
	}

	.share-dialog {
		width: min(28rem, calc(100vw - 2rem));
		padding: 1.25rem;
		background: var(--mf-paper);
	}

	.share-dialog-head {
		display: flex;
		align-items: center;
		justify-content: space-between;
	}

	.share-dialog-head h2 {
		margin: 0;
		font-size: 1.25rem;
	}

	.share-dialog-head form {
		margin: 0;
	}

	.share-dialog-lead {
		margin: 0.25rem 0 1rem;
		color: var(--mf-muted);
	}
</style>
