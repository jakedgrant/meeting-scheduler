<script lang="ts">
	import { onMount, onDestroy } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/stores';
	import { signInHref } from '$lib/next-destination';
	import { user, profile, updateProfile } from '$lib/stores/auth';
	import { calendarEnabled, calendarLoading, calendarStatusError, calendarAccountEmail, calendarRequiresReconnect, calendarRevocationPending, initCalendar, enableCalendarIntegration, disableCalendarIntegration } from '$lib/stores/calendar';

	import { createSessionWork } from '$lib/session-scope';
	import { CALENDAR_DECLINED_MESSAGE, parseCalendarResult } from '$lib/calendar-result';
	import { CONFLICT_WINDOWS, conflictWindow, type ConflictWindowMinutes } from '$lib/conflict-window';
	const work = createSessionWork();
	onDestroy(() => work.dispose());

	let displayName = $state('');
	let avatarUrl = $state('');
	let timezone = $state('UTC');
	let windowMinutes = $state<ConflictWindowMinutes>(0);
	let loading = $state(false);
	let errorMessage = $state('');
	let successMessage = $state('');
	let calendarError = $state('');

	onMount(() => {
		let account: string | null | undefined;
		const stop = user.subscribe(value => {
			if (account === (value?.id ?? null)) return;
			account = value?.id ?? null;
			work.invalidate();
			displayName = ''; avatarUrl = ''; timezone = 'UTC'; windowMinutes = 0;
			loading = false; errorMessage = ''; successMessage = ''; calendarError = '';
		});
		const result = parseCalendarResult(new URLSearchParams(window.location.search).get('calendar'));
		if (result === 'failed') calendarError = 'Google Calendar connection failed. Please try again.';
		if (result === 'cancelled') calendarError = 'Google Calendar connection was cancelled.';
		if (result === 'declined') calendarError = CALENDAR_DECLINED_MESSAGE;
		return stop;
	});

	// Common timezones for the dropdown
	const timezones = [
		'UTC',
		'America/New_York',
		'America/Chicago',
		'America/Denver',
		'America/Los_Angeles',
		'America/Phoenix',
		'America/Anchorage',
		'Pacific/Honolulu',
		'Europe/London',
		'Europe/Paris',
		'Europe/Berlin',
		'Europe/Rome',
		'Europe/Madrid',
		'Asia/Dubai',
		'Asia/Kolkata',
		'Asia/Singapore',
		'Asia/Tokyo',
		'Asia/Hong_Kong',
		'Asia/Shanghai',
		'Australia/Sydney',
		'Australia/Melbourne',
		'Pacific/Auckland',
	];

	// Redirect if not logged in
	$effect(() => {
		if (!$user) {
			goto(signInHref($page.url));
		}
	});

	// Initialize form with current profile data
	$effect(() => {
		if ($profile) {
			displayName = $profile.display_name || '';
			avatarUrl = $profile.avatar_url || '';
			timezone = $profile.timezone || 'UTC';
			windowMinutes = conflictWindow($profile.conflict_window_minutes);
		}
	});

	async function handleSubmit() {
		const isCurrent = work.capture();
		loading = true;
		errorMessage = '';
		successMessage = '';

		// iOS and Android save the window on its own, so an untouched field here must not overwrite
		// a newer choice made on another device.
		const windowChanged = windowMinutes !== conflictWindow($profile?.conflict_window_minutes);
		try {
			await updateProfile({
				display_name: displayName || null,
				avatar_url: avatarUrl || null,
				timezone: timezone || 'UTC',
				...(windowChanged ? { conflict_window_minutes: windowMinutes } : {}),
			});
			if (isCurrent()) successMessage = 'Profile updated successfully!';
		} catch (err) {
			if (isCurrent()) errorMessage = err instanceof Error ? err.message : 'Failed to update profile';
		} finally {
			if (isCurrent()) loading = false;
		}
	}

	async function handleCalendarToggle(enabled: boolean) {
		const isCurrent = work.capture();
		calendarError = '';
		successMessage = '';

		try {
			if (enabled) {
				await enableCalendarIntegration();
				if (isCurrent() && $calendarEnabled) successMessage = 'Google Calendar connected.';
			} else {
				await disableCalendarIntegration();
				if (isCurrent()) successMessage = 'Calendar integration disabled';
			}
		} catch (err) {
			if (isCurrent()) {
				calendarError = err instanceof Error ? err.message : 'Failed to update calendar settings';
				await initCalendar();
			}
		}
	}
</script>

<div class="settings-container">
	<div class="settings-card">
		<div class="header">
			<h1>Profile Settings</h1>
			<button class="back-button" onclick={() => goto('/polls')}>
				← Back to Polls
			</button>
		</div>

		{#if errorMessage}
			<div class="error">{errorMessage}</div>
		{/if}

		{#if successMessage}
			<div class="success">{successMessage}</div>
		{/if}

		<form onsubmit={(e) => { e.preventDefault(); handleSubmit(); }}>
			<div class="form-group">
				<label for="display-name">Display Name</label>
				<input
					id="display-name"
					type="text"
					bind:value={displayName}
					placeholder="Enter your display name"
					disabled={loading}
				/>
				<small class="help-text">This name will be shown to other participants</small>
			</div>

			<div class="form-group">
				<label for="avatar-url">Avatar URL</label>
				<input
					id="avatar-url"
					type="url"
					bind:value={avatarUrl}
					placeholder="https://example.com/avatar.jpg"
					disabled={loading}
				/>
				<small class="help-text">URL to your profile picture</small>
			</div>

			{#if avatarUrl}
				<div class="avatar-preview">
					<img src={avatarUrl} alt="Avatar preview" onerror={(e) => { if (e.currentTarget instanceof HTMLImageElement) e.currentTarget.style.display = 'none'; }} />
				</div>
			{/if}

			<div class="form-group">
				<label for="timezone">Timezone</label>
				<select id="timezone" bind:value={timezone} disabled={loading}>
					{#each timezones as tz}
						<option value={tz}>{tz}</option>
					{/each}
				</select>
				<small class="help-text">Your local timezone for meeting scheduling</small>
			</div>

			<div class="divider"></div>

			<div class="form-group">
				<div class="calendar-header">
					<label for="calendar-toggle">Calendar Integration</label>
					<input
						id="calendar-toggle"
						type="checkbox"
						checked={$calendarEnabled}
						onchange={(e) => handleCalendarToggle(e.currentTarget.checked)}
						disabled={$calendarLoading || loading}
					/>
				</div>
				<small class="help-text">Check busy times in your primary Google Calendar</small>
				{#if $calendarEnabled}
					<div class="calendar-status">✓ Connected to {$calendarAccountEmail || 'Google Calendar'}</div>
				{/if}
				{#if $calendarRequiresReconnect}
					<div class="calendar-error">Reconnect Google Calendar to resume conflict checks.</div>
				{/if}
				{#if $calendarRevocationPending}
					<div class="help-text">Disconnected. Google access revocation is being retried.</div>
				{/if}
				{#if calendarError || $calendarStatusError}
					<div class="calendar-error">{calendarError || $calendarStatusError}</div>
				{/if}
			</div>

			<div class="form-group">
				<label for="conflict-window">Conflict window</label>
				<select id="conflict-window" bind:value={windowMinutes} disabled={loading}>
					{#each CONFLICT_WINDOWS as window}
						<option value={window.minutes}>{window.label}</option>
					{/each}
				</select>
				<small class="help-text">Also flag calendar events that start or end this close to a poll time, except all-day times. Applies on every device.</small>
			</div>

			<div class="form-actions">
				<button type="submit" class="save-button" disabled={loading}>
					{loading ? 'Saving...' : 'Save Changes'}
				</button>
			</div>
		</form>
	</div>
</div>

<style>
	.settings-container {
		display: flex;
		justify-content: center;
		align-items: center;
		min-height: 100vh;
		padding: 1rem;
		box-sizing: border-box;
	}

	.settings-card {
		background: var(--mf-card);
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
		padding: 2rem;
		width: 100%;
		max-width: 600px;
		box-sizing: border-box;
	}

	.header {
		display: flex;
		justify-content: space-between;
		align-items: center;
		margin-bottom: 1.5rem;
	}

	h1 {
		margin: 0;
		font-size: 1.75rem;
	}

	.back-button {
		min-height: 44px;
		padding: 0.5rem 1rem;
		background: var(--mf-card);
		border: 1.5px solid var(--mf-field);
		border-radius: var(--mf-radius-button);
		color: var(--mf-pine);
		font-weight: 600;
		cursor: pointer;
		font-size: 0.875rem;
		transition: background 0.2s;
	}

	.back-button:hover {
		background: var(--mf-sunken);
	}

	.error {
		background: var(--mf-danger-bg);
		color: var(--mf-danger);
		padding: 0.75rem;
		border-radius: 6px;
		margin-bottom: 1rem;
		font-size: 0.875rem;
	}

	.success {
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
		padding: 0.75rem;
		border-radius: 6px;
		margin-bottom: 1rem;
		font-size: 0.875rem;
	}

	form {
		display: flex;
		flex-direction: column;
		gap: 1.5rem;
	}

	.form-group {
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	label {
		font-weight: 500;
		font-size: 0.875rem;
		color: var(--mf-ink);
	}

	input,
	select {
		padding: 0.75rem;
		border: 1px solid var(--mf-field);
		border-radius: 6px;
		font-size: 1rem;
		font-family: inherit;
	}

	input:focus,
	select:focus {
		outline: none;
		border-color: var(--mf-pine);
	}

	input:disabled,
	select:disabled {
		background: var(--mf-sunken);
		cursor: not-allowed;
	}

	.help-text {
		font-size: 0.75rem;
		color: var(--mf-muted);
	}

	.avatar-preview {
		display: flex;
		justify-content: center;
		margin: -0.5rem 0;
	}

	.avatar-preview img {
		width: 100px;
		height: 100px;
		border-radius: 50%;
		object-fit: cover;
		border: 2px solid var(--mf-field);
	}

	.form-actions {
		display: flex;
		justify-content: flex-end;
		margin-top: 0.5rem;
	}

	.save-button {
		padding: 0.75rem 2rem;
		background: var(--mf-pine);
		color: var(--mf-on-pine);
		border: none;
		border-radius: var(--mf-radius-button);
		font-size: 1rem;
		cursor: pointer;
		transition: background 0.2s;
	}

	.save-button:hover:not(:disabled) {
		background: var(--mf-pine-strong);
	}

	.save-button:disabled {
		opacity: 0.6;
		cursor: not-allowed;
	}

	.divider {
		border-top: 1px solid var(--mf-line);
		margin: 0.5rem 0;
	}

	.calendar-header {
		display: flex;
		justify-content: space-between;
		align-items: center;
		gap: 1rem;
	}

	.calendar-header label {
		flex: 1;
		margin: 0;
	}

	input[type='checkbox'] {
		width: 20px;
		height: 20px;
		cursor: pointer;
		flex-shrink: 0;
	}

	input[type='checkbox']:disabled {
		cursor: not-allowed;
		opacity: 0.6;
	}

	.calendar-status {
		margin-top: 0.5rem;
		padding: 0.5rem;
		background: var(--mf-pine-tint);
		color: var(--mf-pine);
		border-radius: 4px;
		font-size: 0.875rem;
	}

	.calendar-error {
		margin-top: 0.5rem;
		padding: 0.5rem;
		background: var(--mf-danger-bg);
		color: var(--mf-danger);
		border-radius: 4px;
		font-size: 0.875rem;
	}
</style>
