// How far before and after a timed option a calendar event still counts as a
// conflict: 15-minute steps up to 3 hours. Stored per account in
// profiles.conflict_window_minutes, whose check constraint holds these same
// choices; see docs/calendar-coverage.md.

const CONFLICT_WINDOW_MINUTES = [0, 15, 30, 45, 60, 75, 90, 105, 120, 135, 150, 165, 180] as const

export type ConflictWindowMinutes = (typeof CONFLICT_WINDOW_MINUTES)[number]

/** A nonzero window as a duration, such as "1 hour, 15 minutes", the way iOS formats it. */
function duration(minutes: number): string {
	const hours = Math.floor(minutes / 60)
	const rest = minutes % 60
	return [
		hours ? `${hours} hour${hours === 1 ? '' : 's'}` : null,
		rest ? `${rest} minutes` : null
	].filter(Boolean).join(', ')
}

export const CONFLICT_WINDOWS = CONFLICT_WINDOW_MINUTES.map(minutes => ({
	minutes,
	label: minutes ? duration(minutes) : 'None'
}))

/** The stored window, or none when the profile is missing or predates the column. */
export function conflictWindow(minutes: number | null | undefined): ConflictWindowMinutes {
	return CONFLICT_WINDOW_MINUTES.find(choice => choice === minutes) ?? 0
}

/** The window's label, such as "1 hour", or null when there is no window. */
export function conflictWindowLabel(minutes: ConflictWindowMinutes): string | null {
	return minutes ? duration(minutes) : null
}

/** Names the window in the check caption, or nothing when there is none. */
export function conflictWindowPhrase(minutes: ConflictWindowMinutes): string {
	const label = conflictWindowLabel(minutes)
	return label ? `, including events within ${label}` : ''
}
