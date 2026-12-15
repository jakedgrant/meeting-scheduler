<script lang="ts">
	import { participantName } from '../poll-results';
	import type { PollParticipant } from '../supabase';

	// `onLeave` is passed only while the viewer belongs to a poll that can still be left.
	let { participants, currentParticipantId, onLeave, leaving = false, leaveError = '' }: {
		participants: PollParticipant[];
		currentParticipantId?: string;
		onLeave?: () => void;
		leaving?: boolean;
		leaveError?: string;
	} = $props();
	const submittedCount = $derived(participants.filter(participant => participant.submitted_at != null).length);
</script>

<div class="participants-section">
	<h2>Participants ({participants.length})</h2>
	<p class="submission-count">{submittedCount} of {participants.length} submitted</p>
	{#if participants.length === 0}
		<p class="no-participants">No participants yet</p>
	{:else}
		<ul class="participants-list">
			{#each participants as participant}
				<li>
					<div class="participant-info">
						<div class="participant-header">
							<span class="participant-name">
								{participantName(participant)}
							</span>
							{#if participant.id === currentParticipantId}
								<span class="you-badge">You</span>
							{/if}
						</div>
						<p class="submission-status">
							{#if participant.submitted_at}
								Submitted <time datetime={participant.submitted_at}>{new Date(participant.submitted_at).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' })}</time>
							{:else}
								Not submitted
							{/if}
						</p>
						{#if participant.comment}
							<p class="participant-comment">{participant.comment}</p>
						{/if}
					</div>
				</li>
			{/each}
		</ul>
	{/if}
	{#if onLeave}
		<div class="leave-section">
			<button type="button" class="leave-button" onclick={onLeave} disabled={leaving}>
				{leaving ? 'Leaving...' : 'Leave Poll'}
			</button>
			<p class="leave-hint">Leaving removes your availability and comment.</p>
		</div>
	{/if}
	{#if leaveError}
		<p class="leave-error" role="alert">{leaveError}</p>
	{/if}
</div>

<style>
	.participants-section {
		background: var(--mf-card);
		padding: 1.5rem;
		border: 1px solid var(--mf-line);
		border-radius: var(--mf-radius-card);
	}
	h2 { margin: 0 0 0.5rem; font-size: 1.125rem; }
	.submission-count { margin: 0 0 1rem; color: var(--mf-muted); font-size: 0.875rem; }
	.submission-status { margin: 0; color: var(--mf-muted); font-size: 0.8125rem; }
	.participants-list {
		list-style: none;
		padding: 0;
		margin: 0;
	}

	.participants-list li {
		padding: 0.75rem 0;
		border-bottom: 1px solid var(--mf-line);
	}

	.participants-list li:last-child {
		border-bottom: none;
	}

	.participant-info {
		min-width: 0;
		overflow-wrap: anywhere;
		display: flex;
		flex-direction: column;
		gap: 0.25rem;
	}

	.participant-header {
		flex-wrap: wrap;
		display: flex;
		align-items: center;
		gap: 0.5rem;
	}

	.participant-comment {
		font-size: 0.8125rem;
		color: var(--mf-muted);
		font-style: italic;
		margin: 0;
		padding-left: 0;
	}

	.you-badge {
		background: var(--mf-pine);
		color: var(--mf-on-pine);
		padding: 0.125rem 0.375rem;
		border-radius: 4px;
		font-size: 0.75rem;
	}

	.leave-section {
		margin-top: 1rem;
		padding-top: 1rem;
		border-top: 1px solid var(--mf-line);
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem 0.75rem;
	}

	.leave-button {
		padding: 0.5rem 1rem;
		border: 1px solid var(--mf-danger);
		border-radius: var(--mf-radius-button);
		background: var(--mf-card);
		color: var(--mf-danger);
		font-size: 0.875rem;
		cursor: pointer;
	}

	.leave-button:hover:not(:disabled) {
		background: var(--mf-danger);
		color: var(--mf-on-danger);
	}

	.leave-button:disabled {
		opacity: 0.6;
		cursor: not-allowed;
	}

	.leave-hint {
		margin: 0;
		color: var(--mf-muted);
		font-size: 0.8125rem;
	}

	.leave-error {
		margin: 0.75rem 0 0;
		color: var(--mf-danger);
		font-size: 0.875rem;
	}

	.no-participants {
		color: var(--mf-muted);
		font-size: 0.875rem;
	}
</style>
