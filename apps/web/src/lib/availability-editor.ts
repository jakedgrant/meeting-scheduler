import { get, writable } from 'svelte/store'
import type { AvailabilityStatus } from './supabase'

export type AvailabilityEntry = {
	time_option_id: string
	status: AvailabilityStatus
	note: string | null
}

export interface AvailabilitySnapshot {
	participant_id: string
	poll_id: string
	version: number
	comment: string | null
	responses: (AvailabilityEntry & { id: string; updated_at: string })[]
	submitted_at?: string | null
	saved_at?: string
	replayed?: boolean
}

export interface AvailabilitySave {
	pollId: string
	participantId: string
	requestId: string
	expectedVersion: number
	responses: AvailabilityEntry[]
	comment: string | null
}

interface EditorState {
	snapshot: AvailabilitySnapshot | null
	responses: Record<string, AvailabilityEntry>
	comment: string
	dirty: boolean
	saving: boolean
	error: string | null
	conflict: boolean
	saved: boolean
}

function draftFrom(snapshot: AvailabilitySnapshot) {
	return {
		responses: Object.fromEntries(snapshot.responses.map(response => [response.time_option_id, {
			time_option_id: response.time_option_id, status: response.status, note: response.note
		}])),
		comment: snapshot.comment ?? ''
	}
}

function saveError(error: unknown): { message: string; conflict: boolean } {
	const failure = error as { code?: string; message?: string }
	if (failure?.code === 'PT409') return { message: CHANGED_ELSEWHERE, conflict: true }
	if (failure?.code === '42501' && failure.message === 'Guest access denied') return {
		message: 'Your guest access is no longer valid. Your draft is kept; join again to continue.', conflict: false
	}
	if (failure?.code === '42501' && failure.message?.startsWith('Poll is not accepting')) return {
		message: 'This poll is no longer accepting responses. Your draft is kept.', conflict: false
	}
	if (failure?.code === 'PGRST202') return {
		message: 'Response saving is temporarily unavailable. Your draft is kept. Please retry after the service is updated.', conflict: false
	}
	return { message: 'We could not confirm your save. Your draft is kept. Retry to confirm it safely.', conflict: false }
}

const CHANGED_ELSEWHERE = 'Your answers changed on another device. Your changes are kept on this device.'

function sameDraft(value: Pick<EditorState, 'responses' | 'comment'>, save: AvailabilitySave) {
	const entries = Object.values(value.responses)
	return entries.length === save.responses.length
		&& save.responses.every(entry => value.responses[entry.time_option_id]?.status === entry.status
			&& value.responses[entry.time_option_id]?.note === entry.note)
		&& (value.comment.trim() || null) === save.comment
}

// The draft stays on the device (spec: localStorage on web) until a save succeeds or it is discarded.
function deviceStorage(): Storage | null {
	try { return typeof localStorage === 'undefined' ? null : localStorage } catch { return null }
}

// Account/poll/participant ownership survives screen recreation and account switches.
// A saved operation retains its exact request UUID and expected version for replay.
const recovery = new Map<string, string>()
const recoveryKey = (owner: string, snapshot: AvailabilitySnapshot) =>
  `meeting-scheduler:availability:${owner}:${snapshot.poll_id}:${snapshot.participant_id}`
const emptyState = (): EditorState => ({
	snapshot: null, responses: {}, comment: '', dirty: false, saving: false, error: null, conflict: false, saved: false
})
function forgetRecovery(key: string) {
	recovery.delete(key)
	try { deviceStorage()?.removeItem(key) } catch { /* Save is authoritative. */ }
}

/**
 * After an explicit sign-out: drops the account's kept drafts and card orders, comments included,
 * so the next person on this browser can't read them. Run after the editor's owner changes, since
 * changing owner writes the current draft one last time.
 */
export function forgetDeviceDrafts(owner: string) {
	const prefixes = [`meeting-scheduler:availability:${owner}:`, `meeting-scheduler:swipe-stack:${owner}:`]
	for (const key of [...recovery.keys()]) if (prefixes.some(prefix => key.startsWith(prefix))) recovery.delete(key)
	try {
		const storage = deviceStorage()
		if (!storage) return
		const keys = Array.from({ length: storage.length }, (_, index) => storage.key(index))
		for (const key of keys) if (key && prefixes.some(prefix => key.startsWith(prefix))) storage.removeItem(key)
	} catch { /* Nothing kept to remove. */ }
}

/** Shared by the poll page and its in-process integration tests. */
export function createAvailabilityEditor(commands: {
	save: (save: AvailabilitySave) => Promise<AvailabilitySnapshot>
	load: (pollId: string, participantId: string) => Promise<AvailabilitySnapshot>
}) {
	const state = writable<EditorState>(emptyState())
	let pending: AvailabilitySave | null = null
	let generation = 0
	let owner: string | null = null
	function remember() {
		const value = get(state)
		if (!owner || !value.snapshot || (!value.dirty && !pending)) return
		const key = recoveryKey(owner, value.snapshot)
		const raw = JSON.stringify({ state: { ...value, saving: false }, pending })
		recovery.set(key, raw)
		try { deviceStorage()?.setItem(key, raw) } catch { /* In-memory recovery still works. */ }
	}
	function clearRecovery(snapshot: AvailabilitySnapshot) {
		if (owner) forgetRecovery(recoveryKey(owner, snapshot))
	}
	function setOwner(next: string | null) {
		if (owner === next) return
		remember()
		generation++
		owner = next
		pending = null
		state.set(emptyState())
	}
	const sameIdentity = (a: AvailabilitySnapshot | null, b: AvailabilitySnapshot) =>
		a?.poll_id === b.poll_id && a.participant_id === b.participant_id

	function initialize(snapshot: AvailabilitySnapshot | null) {
		const current = get(state)
		if (snapshot && sameIdentity(current.snapshot, snapshot) && (current.dirty || current.saving)) return
		if (snapshot === current.snapshot) return
		remember()
		generation++
		pending = null
		if (owner && snapshot) {
			const key = recoveryKey(owner, snapshot)
			try {
				const raw = recovery.get(key) ?? deviceStorage()?.getItem(key) ?? null
				if (raw) {
					const saved = JSON.parse(raw)
					if (sameIdentity(saved.state?.snapshot, snapshot) && typeof saved.state.comment === 'string'
						&& saved.state.responses && typeof saved.state.responses === 'object'
						&& (!saved.pending || (saved.pending.pollId === snapshot.poll_id && saved.pending.participantId === snapshot.participant_id
							&& typeof saved.pending.requestId === 'string' && Number.isSafeInteger(saved.pending.expectedVersion)))) {
						pending = saved.pending
						// A draft based on an older saved version than the one now loaded is a change
						// from another device. An unanswered save keeps its version: retrying it replays.
						const stale = !pending && saved.state.snapshot.version !== snapshot.version
						state.set(stale
							? { ...saved.state, snapshot, saving: false, saved: false, conflict: true, error: CHANGED_ELSEWHERE }
							: { ...saved.state, saving: false, saved: false })
						return
					}
				}
			} catch { /* An unreadable response draft cannot affect server authority. */ }
		}
		state.set({
			snapshot, ...(snapshot ? draftFrom(snapshot) : { responses: {}, comment: '' }),
			dirty: false, saving: false, error: null, conflict: false, saved: false
		})
	}

	// Edits stay allowed during a save: they remain a draft for the next one.
	function edit(update: Partial<Pick<EditorState, 'responses' | 'comment'>>) {
		const current = get(state)
		const next = { ...current, ...update }
		const sameResponses = Object.keys(current.responses).length === Object.keys(next.responses).length
			&& Object.entries(current.responses).every(([id, entry]) =>
				next.responses[id]?.status === entry.status && next.responses[id]?.note === entry.note)
		if (sameResponses && current.comment === next.comment) return
		// DOM input/change events and clicks on an already-selected response do
		// not create a different logical save. Preserve its idempotency key.
		if (!sameResponses || current.comment.trim() !== next.comment.trim()) pending = null
		state.update(value => ({ ...value, ...update, dirty: true, error: null, saved: false }))
		remember()
	}

	/** The save the current draft makes, kept so a retry or a save sent while leaving reuses its request ID. */
	function pendingSave(): AvailabilitySave | null {
		const current = get(state)
		if (!current.snapshot || current.conflict || current.comment.length > 500) return null
		pending ??= {
			pollId: current.snapshot.poll_id, participantId: current.snapshot.participant_id,
			requestId: crypto.randomUUID(), expectedVersion: current.snapshot.version,
			responses: Object.values(current.responses).sort((a, b) => a.time_option_id.localeCompare(b.time_option_id)),
			comment: current.comment.trim() || null
		}
		remember()
		return pending
	}

	/** Returns whether the save succeeded. */
	async function save(): Promise<boolean> {
		const current = get(state)
		if (!current.snapshot || current.saving || current.conflict) return false
		if (current.comment.length > 500) {
			state.update(value => ({ ...value, error: 'Comment must be 500 characters or fewer.' }))
			return false
		}
		const operation = pendingSave()
		if (!operation) return false
		const started = generation
		state.update(value => ({ ...value, saving: true, error: null, saved: false }))
		try {
			const snapshot = await commands.save(operation)
			if (started !== generation) return false
			pending = null
			const latest = get(state)
			if (sameDraft(latest, operation)) {
				clearRecovery(snapshot)
				state.set({ snapshot, ...draftFrom(snapshot), dirty: false, saving: false, error: null, conflict: false, saved: true })
			} else {
				// An edit made while the save was in flight stays a draft on top of the new version.
				state.set({ ...latest, snapshot, dirty: true, saving: false, error: null, conflict: false, saved: true })
				remember()
			}
			return true
		} catch (error) {
			if (started !== generation) return false
			const failure = saveError(error)
			state.update(value => ({ ...value, saving: false, error: failure.message, conflict: failure.conflict }))
			remember()
			return false
		}
	}

	// Explicitly preserve the draft, adopt the latest version, then let the user
	// decide to overwrite it. A conflict must never silently become last-write-wins.
	// Returns the latest snapshot, or null when it could not be read.
	async function reloadAfterConflict(): Promise<AvailabilitySnapshot | null> {
		const current = get(state)
		if (!current.snapshot || current.saving) return null
		const started = generation
		state.update(value => ({ ...value, saving: true }))
		try {
			const snapshot = await commands.load(current.snapshot.poll_id, current.snapshot.participant_id)
			if (started !== generation) return null
			pending = null
			state.update(value => ({
				...value, snapshot, saving: false, conflict: false,
				error: 'The latest saved version is loaded. Your draft is kept. Save your draft to replace the saved responses.'
			}))
			remember()
			return snapshot
		} catch (error) {
			if (started !== generation) return null
			state.update(value => ({ ...value, saving: false, error: 'Could not reload the saved version. Your draft is kept. Please retry.' }))
			return null
		}
	}

	/** Back to the saved response: the draft, its pending save and its stored copy go. */
	function revert() {
		const { snapshot } = get(state)
		if (!snapshot || get(state).saving) return
		clearRecovery(snapshot)
		pending = null
		state.set({ snapshot, ...draftFrom(snapshot), dirty: false, saving: false, error: null, conflict: false, saved: false })
	}

	return {
		subscribe: state.subscribe, initialize, setOwner, save, reloadAfterConflict, revert, pendingSave,
		/** After a change on another device: adopt the latest version, then save this device's draft over it. */
		async keepMine() {
			if (await reloadAfterConflict()) return save()
			return false
		},
		/** After a change on another device: drop this device's draft for the latest version. */
		async useLatest() {
			if (await reloadAfterConflict()) revert()
		},
		invalidate() { remember(); generation++; state.update(value => ({ ...value, saving: false })) },
		/**
		 * Captures the current draft's recovery key before a leave. The returned function
		 * forgets that draft once the leave commits, even if the page has changed owner since.
		 */
		recoveryToForget() {
			const { snapshot } = get(state)
			const key = owner && snapshot ? recoveryKey(owner, snapshot) : null
			return () => { if (key) forgetRecovery(key) }
		},
		/** After leaving the poll: the answers are gone, so their draft and pending save must not return. */
		discard() {
			const { snapshot } = get(state)
			if (snapshot) clearRecovery(snapshot)
			generation++
			pending = null
			state.set(emptyState())
		},
		setResponse: (timeOptionId: string, status: AvailabilityStatus) => edit({
			responses: { ...get(state).responses, [timeOptionId]: {
				time_option_id: timeOptionId, status, note: get(state).responses[timeOptionId]?.note ?? null
			} }
		}),
		clearResponse: (timeOptionId: string) => {
			const { [timeOptionId]: _removed, ...responses } = get(state).responses
			edit({ responses })
		},
		setComment: (comment: string) => edit({ comment })
	}
}
