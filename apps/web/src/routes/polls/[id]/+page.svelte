<script lang="ts">
	import { onMount, onDestroy } from 'svelte';
	import EditPoll from '$lib/components/EditPoll.svelte';
	import TimeOptionRow from '$lib/components/TimeOptionRow.svelte';
	import PollParticipants from '$lib/components/PollParticipants.svelte';
	import type { Poll } from '$lib/supabase';
	import { page } from '$app/stores';
	import { goto } from '$app/navigation';
	import { user } from '$lib/stores/auth';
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
	import { rankTimeOptions, responseSummaries, tallyLabel } from '$lib/response-summary';
	import { createPollPageSession } from '$lib/poll-page-session';
	import { generateICS, downloadICS, generateGoogleCalendarUrl } from '$lib/calendar-utils';
	import { joinFailureMessage, joinPath } from '$lib/join-by-code';
	import { allDayDate, formatCalendarDate } from '$lib/date-time';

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
	const pollAcceptsResponses = $derived(
		$currentPoll?.status === 'active' && (!$currentPoll.closes_at || new Date($currentPoll.closes_at).getTime() > now)
	);
	const canRespond = $derived(!!myParticipant && pollAcceptsResponses && !!$editor.snapshot && !$availabilityLoadError && !$pollRefreshError);

	const MAX_COMMENT_LENGTH = 500;

	// Copy button states
	let codeCopied = $state(false);
	let linkCopied = $state(false);

	// Final date selection
	let selectingFinalDate = $state(false);

	// Add to calendar dropdown
	let showCalendarDropdown = $state(false);

	// Each option's answers counted against the whole roster; null until responses load.
	const summaries = $derived(responseSummaries($currentPollTimeOptions, $currentPollParticipants, $currentPollResponses));
	const sortedTimeOptions = $derived(rankTimeOptions($currentPollTimeOptions, summaries));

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
			selectingFinalDate = false; showCalendarDropdown = false; editingPoll = null;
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

	// Check for calendar conflicts when poll loads and calendar is enabled
	$effect(() => {
		if ($calendarEnabled && $currentPollTimeOptions.length > 0) {
			(async () => {
				await checkCalendarConflicts($currentPollTimeOptions);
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

	function formatDateTime(isoString: string, option?: { start_time: string; is_all_day: boolean }) {
		const date = new Date(isoString);
		return {
			date: formatOptionDate(option ?? { start_time: isoString, is_all_day: false }, {
				weekday: 'short',
				month: 'short',
				day: 'numeric'
			}),
			time: date.toLocaleTimeString('en-US', {
				hour: 'numeric',
				minute: '2-digit'
			})
		};
	}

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

	function copyShareCode() {
		navigator.clipboard.writeText($currentPoll?.share_code || '');
		codeCopied = true;
		setTimeout(() => {
			codeCopied = false;
		}, 2000);
	}

	// Code links include a title preview before joining; UUID links also offer a join action.
	const shareLink = $derived(
		typeof window !== 'undefined' && $currentPoll ? window.location.origin + joinPath($currentPoll.share_code) : ''
	);

	function copyShareLink() {
		navigator.clipboard.writeText(shareLink);
		linkCopied = true;
		setTimeout(() => {
			linkCopied = false;
		}, 2000);
	}

	async function selectFinalDate(timeOption: typeof $currentPollTimeOptions[0]) {
		// Format the date for display
		const startDate = new Date(timeOption.start_time);
		const endDate = new Date(timeOption.end_time);

		const dateStr = formatOptionDate(timeOption, {
			month: 'long',
			day: 'numeric',
			year: 'numeric'
		});

		let dateTimeStr;
		if (timeOption.is_all_day) {
			dateTimeStr = dateStr;
		} else {
			const startTime = startDate.toLocaleTimeString('en-US', {
				hour: 'numeric',
				minute: '2-digit'
			});
			const endTime = endDate.toLocaleTimeString('en-US', {
				hour: 'numeric',
				minute: '2-digit'
			});
			dateTimeStr = `${dateStr} ${startTime} - ${endTime}`;
		}

		if (!confirm(`Set ${dateTimeStr} as the final meeting time? All participants will be notified.`)) {
			return;
		}

		const isCurrent = pageSession.capture();
		selectingFinalDate = true;
		try {
			await setSelectedFinalDate(pollId, timeOption.id);
		} catch (err) {
			if (isCurrent()) alert('Failed to set final date. Please try again.');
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
		showCalendarDropdown = false;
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
		showCalendarDropdown = false;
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

<div class="poll-detail">
	{#if $calendarStatusError}
		<p role="status">{$calendarStatusError}</p>
		{#if $calendarUnchecked.size > 0}
			<button class="btn secondary" disabled={$calendarLoading} onclick={() => checkCalendarConflicts($currentPollTimeOptions)}>Retry calendar check</button>
		{/if}
	{:else if $calendarEnabled && $calendarCoverage}
		<p class="calendar-coverage">Checked Google Calendar ({$calendarCoverage}).</p>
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
			<a href="/polls">Back to Polls</a>
		</div>
	{:else}
		{#if $pollRefreshError}
			<p class="error" role="alert">{$pollRefreshError}</p>
			<button class="btn secondary" onclick={() => detail?.refresh()}>Retry refreshing poll</button>
		{/if}
		<header>
			<a href="/polls" class="back-link">&larr; Back to Polls</a>
			<div class="poll-header">
				<div>
					<h1>{$currentPoll.title}</h1>
					<span class="status-badge status-{$currentPoll.status}">{$currentPoll.status}</span>
				</div>
				{#if isCreator}
					<button class="btn secondary edit-poll" onclick={() => { editingPoll = $currentPoll; }} disabled={savingResponses || joiningPoll || selectingFinalDate}>Edit Poll</button>
				{/if}
			</div>
			{#if $currentPoll.description}
				<p class="description">{$currentPoll.description}</p>
			{/if}
			{#if $currentPoll.location}
				<p class="location">Location: {$currentPoll.location}</p>
			{/if}
			{#if $currentPoll.closes_at}
				{@const dueDate = new Date($currentPoll.closes_at)}
				{@const isPastDue = dueDate < new Date()}
				{@const isClosingSoon = !isPastDue && dueDate.getTime() - Date.now() < 24 * 60 * 60 * 1000}
				<p class="due-date {isPastDue ? 'past-due' : ''} {isClosingSoon ? 'closing-soon' : ''}">
					Response deadline: {dueDate.toLocaleDateString('en-US', {
						weekday: 'short',
						month: 'short',
						day: 'numeric',
						year: 'numeric'
					})}
					{#if isPastDue}
						(Past due)
					{:else if isClosingSoon}
						(Closes soon!)
					{/if}
				</p>
			{/if}
		</header>

		{#if editingPoll && isCreator && editingPoll.id === $currentPoll.id}
			{#key `${pollId}:${$sessionIdentity.generation}`}
				<EditPoll poll={editingPoll} onClose={() => { editingPoll = null; }} />
			{/key}
		{/if}

		{#if $currentPoll.status === 'active'}
			<div class="share-section">
				<p>Share this poll with participants:</p>
				<div class="share-code-display">
					<div class="share-code-label">Share Code:</div>
					<div class="share-code-value">{$currentPoll.share_code}</div>
					<button class="btn secondary" onclick={copyShareCode}>
						{#if codeCopied}
							✓ Copied!
						{:else}
							Copy Code
						{/if}
					</button>
				</div>
				<div class="share-row">
					<input type="text" readonly value={shareLink} />
					<button class="btn secondary" onclick={copyShareLink}>
						{#if linkCopied}
							✓ Copied!
						{:else}
							Copy Link
						{/if}
					</button>
				</div>
			</div>
		{/if}

		{#if !myParticipant && pollAcceptsResponses}
			{@render joinPrompt()}
		{/if}

		{#if $currentPoll.selected_start_time && $currentPoll.selected_end_time}
			{@const selectedFormatted = formatDateTime($currentPoll.selected_start_time, selectedOption)}
			{@const selectedEndFormatted = formatDateTime($currentPoll.selected_end_time)}
			<div class="final-date-display">
				<div class="final-date-header">
					<h2>Final Meeting Time Selected</h2>
					<div class="calendar-dropdown-container">
						<button class="btn primary add-to-calendar-btn" onclick={() => (showCalendarDropdown = !showCalendarDropdown)}>
							📅 Add to Calendar
						</button>
						{#if showCalendarDropdown}
							<div class="calendar-dropdown">
								<button class="calendar-option" onclick={addToGoogleCalendar}>
									<span class="option-icon">🌐</span>
									<span>Google Calendar</span>
								</button>
								<button class="calendar-option" onclick={addToCalendarICS}>
									<span class="option-icon">📱</span>
									<span>Apple/Outlook Calendar</span>
								</button>
							</div>
						{/if}
					</div>
				</div>
				<div class="final-date-card">
					<div class="final-date-info">
						<div class="date">{selectedFormatted.date}</div>
						<div class="time">{selectedOption?.is_all_day ? 'All day' : `${selectedFormatted.time} - ${selectedEndFormatted.time}`}</div>
					</div>
				</div>
			</div>
		{:else if isCreator && $currentPoll.status === 'closed'}
			<div class="final-date-selection">
				<h2>Select Final Meeting Time</h2>
				<p class="selection-prompt">Choose the best time based on availability:</p>
				<div class="time-options-list">
					{#each sortedTimeOptions as option}
						{@const formatted = formatDateTime(option.start_time, option)}
						{@const endFormatted = formatDateTime(option.end_time)}
						{@const stats = summaries?.get(option.id)}

						<div class="time-option-card selectable">
							<div class="time-info">
								<div class="date">{formatted.date}</div>
								<div class="time">
									{#if option.is_all_day}
										All day
									{:else}
										{formatted.time} - {endFormatted.time}
									{/if}
								</div>
							</div>

							{#if stats}
								<div class="response-stats" role="img" aria-label={tallyLabel(stats)}>
									<span class="stat available" title="Available">{stats.available}</span>
									<span class="stat maybe" title="Maybe">{stats.maybe}</span>
									<span class="stat unavailable" title="Unavailable">{stats.unavailable}</span>
									<span class="stat no_response" title="No response">{stats.noResponse}</span>
								</div>
							{/if}

							<button class="select-btn" onclick={() => selectFinalDate(option)} disabled={selectingFinalDate}>
								{selectingFinalDate ? 'Selecting...' : 'Select'}
							</button>
						</div>
					{/each}
				</div>
			</div>
		{/if}

		<div class="content-grid">
			<div class="availability-section">
				<h2 class="time-options-heading">Time options</h2>

				<div class="time-options-card">
					{#each $currentPollTimeOptions as option (option.id)}
						<TimeOptionRow
							{option}
							pollZone={$currentPoll.timezone}
							now={new Date(now)}
							calendarStatus={$calendarConflicts.has(option.id) ? 'busy' : $calendarUnchecked.has(option.id) ? 'unchecked' : 'free'}
							summary={summaries?.get(option.id) ?? null}
							showTallies={true /* No poll setting hides the tally yet. */}
							{canRespond}
							disabled={savingResponses}
							response={localResponses[option.id]?.status}
							onrespond={status => setResponse(option.id, status)}
							onshowresponses={() => goto(`/polls/${pollId}/times/${option.id}`)}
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
							<p>{formatDateTime($currentPollTimeOptions.find(option => option.id === response.time_option_id)?.start_time ?? '').date}: {response.status}</p>
						{/each}
						<p>Comment: {$editor.snapshot.comment || 'None'}</p>
					</details>
				{/if}
				{#if myParticipant && !pollAcceptsResponses}
					<p>This poll is no longer accepting responses.</p>
				{/if}
				{#if canRespond}
					<div class="comment-section">
						<div class="comment-header">
							<label for="participant-comment" class="comment-label">Add a comment (optional)</label>
							<span class="comment-count">{localComment.length}/{MAX_COMMENT_LENGTH}</span>
						</div>
						<textarea
							id="participant-comment"
							value={localComment}
							onchange={(e) => handleCommentChange(e.currentTarget.value)}
							oninput={(e) => handleCommentChange(e.currentTarget.value)}
							placeholder="e.g., I'm flexible on timing, or I can only attend virtually..."
							rows="3"
							class="comment-textarea"
							maxlength={MAX_COMMENT_LENGTH}
							disabled={savingResponses}
						></textarea>
						{#if commentError}
							<p class="comment-error">{commentError}</p>
						{/if}
					</div>
					<div class="save-section">
						<button class="btn primary" onclick={saveResponses} disabled={savingResponses || $editor.conflict}>
							{savingResponses ? 'Saving...' : $editor.error ? 'Retry Save' : 'Save Responses'}
						</button>
					</div>
				{/if}
			</div>

			<PollParticipants
				participants={$currentPollParticipants}
				currentParticipantId={myParticipant?.id}
				onLeave={myParticipant && pollAcceptsResponses ? handleLeavePoll : undefined}
				leaving={leavingPoll}
				{leaveError}
			/>
		</div>

		{#if isCreator && $currentPoll.status === 'active'}
			<div class="close-poll-section">
				<button class="btn secondary" onclick={closePoll}>Close Poll</button>
			</div>
		{/if}
	{/if}
</div>

<style>
	.poll-detail {
		max-width: 900px;
		margin: 0 auto;
		padding: 2rem;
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

	.back-link {
		color: var(--mf-muted);
		text-decoration: none;
		font-size: 0.875rem;
	}

	.back-link:hover {
		color: var(--mf-ink);
	}

	.poll-header {
		display: flex;
		justify-content: space-between;
		align-items: flex-start;
		margin-top: 0.5rem;
		gap: 1rem;
	}

	.poll-header > div { flex: 1; min-width: 0; overflow-wrap: anywhere; }

	.edit-poll { margin-inline-start: auto; flex-shrink: 0; }

	.poll-header h1 {
		margin: 0;
		display: inline;
	}

	.status-badge {
		display: inline-block;
		padding: 0.1875rem 0.625rem;
		border-radius: 999px;
		font-size: 0.75rem;
		font-weight: 600;
		text-transform: capitalize;
		vertical-align: middle;
		margin-left: 0.5rem;
	}

	.status-draft {
		background: var(--mf-sunken);
		color: var(--mf-muted);
	}

	.status-active {
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
	}

	.status-closed {
		background: var(--mf-warn-bg);
		color: var(--mf-ink);
	}

	.description {
		color: var(--mf-muted);
		margin: 0.5rem 0;
	}

	.location {
		color: var(--mf-muted);
		font-size: 0.875rem;
		margin: 0.25rem 0;
	}

	.due-date {
		color: var(--mf-muted);
		font-size: 0.875rem;
		margin: 0.5rem 0;
		font-weight: 500;
	}

	.due-date.closing-soon,
	.due-date.past-due {
		width: fit-content;
		padding: 0.25rem 0.625rem;
		border-radius: var(--mf-radius-field);
		color: var(--mf-ink);
		font-weight: 600;
	}

	.due-date.closing-soon {
		background: var(--mf-warn-bg);
	}

	.due-date.past-due {
		background: var(--mf-danger-bg);
		color: var(--mf-danger);
	}

	.creator-actions {
		display: flex;
		gap: 0.5rem;
	}

	.share-section {
		background: var(--mf-sunken);
		padding: 1rem;
		border-radius: var(--mf-radius-card);
		margin: 1.5rem 0;
	}

	.share-section p {
		margin: 0 0 0.75rem;
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.share-code-display {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		background: var(--mf-card);
		padding: 1rem;
		border-radius: var(--mf-radius-button);
		margin-bottom: 1rem;
		border: 2px solid var(--mf-pine);
	}

	.share-code-label {
		font-size: 0.875rem;
		color: var(--mf-muted);
		font-weight: 500;
	}

	.share-code-value {
		font-family: monospace;
		font-size: 1.5rem;
		font-weight: 700;
		letter-spacing: 0.15em;
		color: var(--mf-pine);
		flex: 1;
	}

	.share-row {
		display: flex;
		gap: 0.5rem;
	}

	.share-row input {
		flex: 1;
		font-size: 0.875rem;
	}

	.content-grid {
		display: grid;
		grid-template-columns: 1fr 280px;
		gap: 2rem;
		margin-top: 2rem;
	}

	@media (max-width: 768px) {
		.content-grid {
			grid-template-columns: 1fr;
		}
	}

	.availability-section {
		background: var(--mf-card);
		border-radius: var(--mf-radius-card);
		padding: 1.5rem;
		border: 1px solid var(--mf-line);
	}

	.availability-section h2 {
		margin: 0 0 1rem;
		font-size: 1.125rem;
	}

	.join-prompt {
		background: var(--mf-sunken);
		padding: 1rem;
		border-radius: var(--mf-radius-card);
		margin: 1.5rem 0;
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

	.availability-section .time-options-heading {
		margin: 0 0 0.5rem;
		font-size: 0.875rem;
		font-weight: 600;
		font-family: var(--mf-font-body);
		color: var(--mf-muted);
	}

	/* The section is already a card, so a hairline sets the list apart. */
	.time-options-card {
		padding: 0 14px;
		border: 1px solid var(--mf-line);
		border-radius: 14px;
		background: var(--mf-card);
	}

	.time-options-card > :global(* + *) {
		border-top: 1px solid var(--mf-line);
	}

	.time-options-list {
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	.time-option-card {
		display: flex;
		align-items: center;
		gap: 1rem;
		padding: 1rem;
		border: 1px solid var(--mf-line);
		border-radius: 14px;
		flex-wrap: wrap;
	}

	.time-info {
		flex: 1;
		min-width: 150px;
	}

	.time-info .date {
		font-weight: 600;
	}

	.calendar-coverage {
		color: var(--mf-muted);
		font-size: 0.875rem;
	}

	.time-info .time {
		font-size: 0.875rem;
		color: var(--mf-muted);
	}

	.response-stats {
		display: flex;
		gap: 0.5rem;
	}

	.stat {
		display: inline-flex;
		align-items: center;
		justify-content: center;
		width: 28px;
		height: 28px;
		border-radius: 50%;
		font-size: 0.75rem;
		font-weight: 500;
	}

	.stat.available {
		background: var(--mf-yes);
		color: var(--mf-on-yes);
	}

	.stat.maybe {
		background: var(--mf-maybe);
		color: var(--mf-on-maybe);
	}

	.stat.unavailable {
		background: var(--mf-no);
		color: var(--mf-on-no);
	}

	.stat.no_response {
		box-sizing: border-box;
		border: 2px dashed var(--mf-no);
		color: var(--mf-muted);
	}

	.comment-section {
		margin-top: 1.5rem;
		padding-top: 1rem;
		border-top: 1px solid var(--mf-line);
	}

	.comment-header {
		display: flex;
		justify-content: space-between;
		align-items: center;
		margin-bottom: 0.5rem;
	}

	.comment-label {
		font-size: 0.875rem;
		font-weight: 600;
		color: var(--mf-ink);
	}

	.comment-count {
		font-size: 0.75rem;
		color: var(--mf-muted);
	}

	.comment-textarea {
		width: 100%;
		font-size: 0.9375rem;
		resize: vertical;
		min-height: 80px;
	}

	.comment-error {
		font-size: 0.8125rem;
		color: var(--mf-danger);
		margin: 0.5rem 0 0 0;
	}

	.save-section {
		margin-top: 1rem;
		text-align: right;
	}

	.close-poll-section {
		margin-top: 2rem;
		padding-top: 2rem;
		border-top: 1px solid var(--mf-line);
		text-align: center;
	}

	.final-date-display,
	.final-date-selection {
		background: var(--mf-card);
		border-radius: var(--mf-radius-card);
		padding: 1.5rem;
		margin: 1.5rem 0;
		border: 1px solid var(--mf-line);
	}

	.final-date-header {
		display: flex;
		justify-content: space-between;
		align-items: center;
		margin-bottom: 1rem;
		gap: 1rem;
		flex-wrap: wrap;
	}

	.final-date-display h2,
	.final-date-selection h2 {
		margin: 0;
		font-size: 1.25rem;
		color: var(--mf-ink);
	}

	/* The day picked: pine, with the marigold dot for the day that works. */
	.final-date-card {
		position: relative;
		background: var(--mf-pine);
		border-radius: 20px;
		padding: 1.5rem 1.5rem 1.5rem 3rem;
		color: var(--mf-on-pine);
	}

	.final-date-card::before {
		content: '';
		position: absolute;
		top: 1.875rem;
		left: 1.5rem;
		width: 10px;
		height: 10px;
		border-radius: 50%;
		background: var(--mf-marigold);
	}

	.final-date-info .date {
		font-family: var(--mf-font-display);
		font-size: 1.625rem;
		font-weight: 800;
		letter-spacing: -0.01em;
		line-height: 1.15;
		margin-bottom: 0.5rem;
	}

	.final-date-info .time {
		font-size: 1.0625rem;
	}

	.selection-prompt {
		margin: 0 0 1rem;
		color: var(--mf-muted);
		font-size: 0.875rem;
	}

	.time-option-card.selectable {
		cursor: pointer;
		transition: all 0.2s ease;
		border: 2px solid var(--mf-line);
	}

	.time-option-card.selectable:hover {
		border-color: var(--mf-pine);
		background: var(--mf-pine-tint);
	}

	.select-btn {
		min-height: 44px;
		padding: 0.5rem 1rem;
		background: var(--mf-pine);
		color: var(--mf-on-pine);
		border: none;
		border-radius: var(--mf-radius-button);
		font-size: 0.875rem;
		font-weight: 600;
		cursor: pointer;
		transition: background 0.2s;
	}

	.select-btn:hover:not(:disabled) {
		background: var(--mf-pine-strong);
	}

	.select-btn:disabled {
		opacity: 0.6;
		cursor: not-allowed;
	}

	.calendar-dropdown-container {
		position: relative;
	}

	.add-to-calendar-btn {
		white-space: nowrap;
	}

	.calendar-dropdown {
		position: absolute;
		top: 100%;
		right: 0;
		margin-top: 0.5rem;
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-button);
		box-shadow: 0 8px 24px rgb(0 0 0 / 0.15);
		min-width: 220px;
		overflow: hidden;
		z-index: 10;
	}

	.calendar-option {
		display: flex;
		align-items: center;
		gap: 0.75rem;
		width: 100%;
		padding: 0.75rem 1rem;
		background: var(--mf-card);
		color: var(--mf-ink);
		border: none;
		cursor: pointer;
		font-size: 0.875rem;
		text-align: left;
		transition: background 0.15s;
	}

	.calendar-option:hover {
		background: var(--mf-sunken);
	}

	.calendar-option:not(:last-child) {
		border-bottom: 1px solid var(--mf-line);
	}

	.option-icon {
		font-size: 1.125rem;
	}
</style>
