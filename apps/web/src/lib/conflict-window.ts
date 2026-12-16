// How far before and after a timed option a calendar event still counts as a
// conflict. Stored per account in profiles.conflict_window_minutes, whose check
// constraint holds these same choices; see docs/calendar-coverage.md.

export const CONFLICT_WINDOWS = [
	{ minutes: 0, label: 'None' },
	{ minutes: 15, label: '15 minutes' },
	{ minutes: 30, label: '30 minutes' },
	{ minutes: 60, label: '1 hour' },
	{ minutes: 120, label: '2 hours' }
] as const

export type ConflictWindowMinutes = (typeof CONFLICT_WINDOWS)[number]['minutes']

/** The stored window, or none when the profile is missing or predates the column. */
export function conflictWindow(minutes: number | null | undefined): ConflictWindowMinutes {
	return CONFLICT_WINDOWS.find(window => window.minutes === minutes)?.minutes ?? 0
}

/** The window's label, such as "1 hour", or null when there is no window. */
export function conflictWindowLabel(minutes: ConflictWindowMinutes): string | null {
	return minutes ? (CONFLICT_WINDOWS.find(window => window.minutes === minutes)?.label ?? null) : null
}

/** Names the window in the check caption, or nothing when there is none. */
export function conflictWindowPhrase(minutes: ConflictWindowMinutes): string {
	const label = conflictWindowLabel(minutes)
	return label ? `, including events within ${label}` : ''
}
