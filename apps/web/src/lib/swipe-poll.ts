import type { AvailabilityStatus, PollTimeOption } from './supabase'
import { allDayDate, calendarDate, formatCalendarDate } from './date-time'
import { optionTimeLabel, timeRangeLabel } from './time-option-labels'

/** How far a card travels, in CSS px, before letting go answers it. */
export const SWIPE_THRESHOLD = 90
/** How far a card travels before a direction leads and its stamp starts to show. */
export const LEAD_DISTANCE = 8
/** How far the top card travels before the card behind it is fully in front. */
export const PROMOTE_DISTANCE = 120
/** The fly-off and how long gestures on a leaving card are ignored. */
export const FLY_MS = 260
export const FLY_REDUCED_MS = 150

/**
 * The answer a drag gives once released, or null when the card springs back. Up is checked first,
 * so a diagonal drag is Maybe only when it is more up than sideways.
 */
export function swipeAnswer(dx: number, dy: number): AvailabilityStatus | null {
	if (-dy > SWIPE_THRESHOLD && -dy > Math.abs(dx)) return 'maybe'
	if (dx > SWIPE_THRESHOLD) return 'available'
	if (dx < -SWIPE_THRESHOLD) return 'unavailable'
	return null
}

/** The answer a drag leans toward while the card is held, for its stamp and tint. */
export function leadingAnswer(dx: number, dy: number): AvailabilityStatus | null {
	if (-dy > Math.abs(dx) && -dy > LEAD_DISTANCE) return 'maybe'
	if (dx > LEAD_DISTANCE) return 'available'
	if (dx < -LEAD_DISTANCE) return 'unavailable'
	return null
}

/**
 * How far along a drag is: `stamp` is the stamp's opacity (fully on at the threshold), `tint` the
 * tint's, and `promote` how far the card behind has moved to the front.
 */
export function dragProgress(dx: number, dy: number) {
	const travel = Math.max(Math.abs(dx), -dy, 0)
	const stamp = Math.min(1, travel / SWIPE_THRESHOLD)
	return { stamp, tint: stamp * 0.12, promote: Math.min(1, travel / PROMOTE_DISTANCE) }
}

/** The stack after a skip: the top card goes to the back. A lone card stays. */
export function skipped(order: readonly string[]): string[] {
	return order.length < 2 ? [...order] : [...order.slice(1), order[0]]
}

/**
 * The stack to show: options not answered yet, in a stored order when there is one (from an
 * unfinished visit), followed by any others in the poll's order.
 */
export function stackOrder(
	options: readonly Pick<PollTimeOption, 'id'>[],
	answered: ReadonlySet<string>,
	stored: readonly string[] = []
): string[] {
	const open = options.map(option => option.id).filter(id => !answered.has(id))
	const kept = stored.filter(id => open.includes(id))
	return [...new Set([...kept, ...open])]
}

export interface StatusCounts { available: number; maybe: number; unavailable: number }

export function statusCounts(statuses: Iterable<AvailabilityStatus>): StatusCounts {
	const counts: StatusCounts = { available: 0, maybe: 0, unavailable: 0 }
	for (const status of statuses) counts[status]++
	return counts
}

/** "3 available", "1 maybe", "2 unavailable", leaving out the ones with none. */
export function countChips(counts: StatusCounts): { status: AvailabilityStatus; label: string }[] {
	return (['available', 'maybe', 'unavailable'] as const)
		.filter(status => counts[status] > 0)
		.map(status => ({ status, label: `${counts[status]} ${status}` }))
}

export const statusLabels: Record<AvailabilityStatus, string> = {
	available: 'Available', maybe: 'Maybe', unavailable: 'Unavailable'
}

/** Comments compare without their surrounding spaces, as the server stores them. */
export function commentChanged(draft: string, saved: string | null | undefined): boolean {
	return draft.trim() !== (saved ?? '').trim()
}

/**
 * Unsaved changes after a saved response: each answer that differs from the saved one, plus one
 * for a changed comment.
 */
export function unsavedChangeCount(
	draft: Readonly<Record<string, { status: AvailabilityStatus } | undefined>>,
	saved: readonly { time_option_id: string; status: AvailabilityStatus }[],
	draftComment: string,
	savedComment: string | null | undefined
): number {
	const savedStatus = new Map(saved.map(response => [response.time_option_id, response.status]))
	const ids = new Set([...savedStatus.keys(), ...Object.keys(draft).filter(id => draft[id])])
	let count = 0
	for (const id of ids) if (draft[id]?.status !== savedStatus.get(id)) count++
	return count + (commentChanged(draftComment, savedComment) ? 1 : 0)
}

export const unsavedLabel = (count: number) => count === 1 ? '1 unsaved change' : `${count} unsaved changes`

/** "1 hr 30 min", "45 min", "2 hr"; an all-day option is "Any time that day". */
export function durationLabel(option: Pick<PollTimeOption, 'start_time' | 'end_time' | 'is_all_day'>): string {
	if (option.is_all_day) return 'Any time that day'
	const minutes = Math.round((Date.parse(option.end_time) - Date.parse(option.start_time)) / 60000)
	const hours = Math.floor(minutes / 60)
	const rest = minutes % 60
	return [hours ? `${hours} hr` : '', rest ? `${rest} min` : ''].filter(Boolean).join(' ') || '0 min'
}

/** A time range read aloud: "7:00 to 8:30 PM" rather than a dash. */
export function spokenTime(label: string): string {
	return label.replace(/\s*[–-]\s*/g, ' to ')
}

/** Everything a card and its labels show about one option. */
export interface OptionCard {
	id: string
	weekday: string
	date: string
	short: string
	long: string
	time: string
	length: string
	position: number
}

export function optionCard(
	option: Pick<PollTimeOption, 'id' | 'start_time' | 'end_time' | 'is_all_day'>,
	position: number,
	pollZone: string,
	viewerZone: string
): OptionCard {
	const day = option.is_all_day ? allDayDate(option, pollZone) : calendarDate(option.start_time, viewerZone)
	const format = (options: Intl.DateTimeFormatOptions) => formatCalendarDate(day, options)
	return {
		id: option.id,
		weekday: format({ weekday: 'long' }),
		date: format({ month: 'short', day: 'numeric' }),
		short: format({ weekday: 'short', month: 'short', day: 'numeric' }),
		long: format({ weekday: 'long', month: 'long', day: 'numeric' }),
		time: optionTimeLabel(option, viewerZone),
		length: durationLabel(option),
		position
	}
}

/** What a card's calendar section shows. */
export type CardCalendar =
	| { kind: 'hidden' }
	| { kind: 'loading' }
	| { kind: 'failed' }
	| { kind: 'free' }
	| { kind: 'busy'; rows: { title: string; source: string }[] }

/**
 * A card's calendar section from the Google free/busy check. It never names an event: Google gives
 * only busy times, so each row is "Busy" with the time when the check returned it.
 */
export function cardCalendar(input: {
	connected: boolean
	loading: boolean
	busy: boolean
	unchecked: boolean
	intervals: readonly { start: string; end: string }[]
	viewerZone: string
}): CardCalendar {
	if (!input.connected) return { kind: 'hidden' }
	if (input.busy) {
		const rows = input.intervals.length
			? input.intervals.map(interval => ({
				title: 'Busy', source: `Google Calendar · ${timeRangeLabel(interval.start, interval.end, input.viewerZone)}`
			}))
			: [{ title: 'Busy', source: 'Google Calendar' }]
		return { kind: 'busy', rows }
	}
	if (input.unchecked) return { kind: 'failed' }
	if (input.loading) return { kind: 'loading' }
	return { kind: 'free' }
}

export function calendarHeading(calendar: CardCalendar): string {
	if (calendar.kind !== 'busy') return 'Your calendar'
	const count = calendar.rows.length
	return count === 1 ? '1 conflict on your calendar' : `${count} conflicts on your calendar`
}

/** The card's screen reader label: its date, time and calendar status. */
export function cardLabel(card: OptionCard, calendar: CardCalendar): string {
	const base = `${card.long}, ${spokenTime(card.time)}.`
	switch (calendar.kind) {
		case 'free': return `${base} You're free.`
		case 'failed': return `${base} Couldn't check your calendar.`
		case 'busy': {
			const count = calendar.rows.length
			const rows = calendar.rows.map(row => `${row.title}, ${spokenTime(row.source)}`).join('; ')
			return `${base} ${count === 1 ? '1 conflict' : `${count} conflicts`}: ${rows}.`
		}
		default: return base
	}
}

/** Where the device keeps an unfinished stack's order, per poll and person. */
export const stackKey = (owner: string, pollId: string) => `meeting-scheduler:swipe-stack:${owner}:${pollId}`

export function readStoredStack(storage: Pick<Storage, 'getItem'> | undefined, key: string): string[] {
	try {
		const value = JSON.parse(storage?.getItem(key) ?? '[]')
		return Array.isArray(value) ? value.filter((id): id is string => typeof id === 'string') : []
	} catch {
		return []
	}
}

export function writeStoredStack(storage: Pick<Storage, 'setItem' | 'removeItem'> | undefined, key: string, order: readonly string[]) {
	try {
		if (order.length) storage?.setItem(key, JSON.stringify(order))
		else storage?.removeItem(key)
	} catch { /* The stack still resumes in the poll's order. */ }
}

/** "Saved Dec 16", from the latest change in a saved response. */
export function savedDateLabel(responses: readonly { updated_at: string }[], viewerZone: string): string | null {
	const latest = Math.max(...responses.map(response => Date.parse(response.updated_at)).filter(Number.isFinite))
	if (!Number.isFinite(latest)) return null
	return formatCalendarDate(calendarDate(new Date(latest), viewerZone), { month: 'short', day: 'numeric' })
}

/** Initials for the avatars of who said yes: "Dana Lee" → "DL", "Mike" → "M". */
export function initials(name: string): string {
	const words = name.trim().split(/\s+/).filter(Boolean)
	return words.slice(0, 2).map(word => [...word][0]?.toUpperCase() ?? '').join('') || '?'
}
