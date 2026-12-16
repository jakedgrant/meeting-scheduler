import { writable } from 'svelte/store'
import { sessionIdentity } from './session-scope'
import type { AvailabilitySave, AvailabilitySnapshot } from './availability-editor'

/** What the screen after a leave-save says: saved with an Undo, undone, or the save failed. */
export type LeaveToast =
	| { kind: 'updated'; pollId: string; undo: () => Promise<boolean> }
	| { kind: 'undone'; pollId: string }
	| { kind: 'failed'; pollId: string }

export const UPDATED_TOAST_MS = 8000
export const UNDONE_TOAST_MS = 2000

let sequence = 0
export const leaveToast = writable<(LeaveToast & { id: number }) | null>(null)
// The toast and its Undo belong to the account that left; a sign-out or switch ends them.
let generation: number | null = null
sessionIdentity.subscribe(identity => {
	if (generation !== null && identity.generation !== generation) leaveToast.set(null)
	generation = identity.generation
})
/** Bumped after an Undo goes through, so a page showing results can fetch them again. */
export const leaveUndone = writable(0)

export function showLeaveToast(toast: LeaveToast) {
	leaveToast.set({ ...toast, id: ++sequence })
}

/** Editing the poll again drops its Undo: Undo would bring back the version before the leave-save. */
export function dismissLeaveToast(pollId: string) {
	leaveToast.update(current => current?.pollId === pollId ? null : current)
}

/**
 * The save that undoes a leave-save: the version before it, sent over the version it made. Another
 * device's change in between fails it with a conflict rather than overwriting.
 */
export function undoSave(previous: AvailabilitySnapshot, current: AvailabilitySnapshot): AvailabilitySave {
	return {
		pollId: current.poll_id,
		participantId: current.participant_id,
		requestId: crypto.randomUUID(),
		expectedVersion: current.version,
		responses: previous.responses
			.map(({ time_option_id, status, note }) => ({ time_option_id, status, note }))
			.sort((a, b) => a.time_option_id.localeCompare(b.time_option_id)),
		comment: previous.comment
	}
}
