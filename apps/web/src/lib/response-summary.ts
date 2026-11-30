import type { AvailabilityResponse, AvailabilityStatus, PollParticipant, PollTimeOption } from './supabase'

/** Where one participant stands on one time option in the results: their answer, or no response. */
export type ResponseOutcome = AvailabilityStatus | 'no_response'

/** Where the poll's participants stand on one time option. */
export interface ResponseSummary {
	available: number
	maybe: number
	unavailable: number
	noResponse: number
}

/**
 * Each option's summary, counted against the roster: each participant counts once per option, so
 * the four counts add up to the participant count. Responses from someone not in the roster are
 * ignored, and a participant's last response to an option wins. Null while responses are not
 * loaded, so a missing read never shows as "no response".
 */
export function responseSummaries(
	options: readonly Pick<PollTimeOption, 'id'>[],
	participants: readonly Pick<PollParticipant, 'id'>[],
	responses: readonly Pick<AvailabilityResponse, 'participant_id' | 'time_option_id' | 'status'>[] | null
): Map<string, ResponseSummary> | null {
	if (!responses) return null
	const roster = new Set(participants.map(participant => participant.id))
	const summaries = new Map(options.map(option =>
		[option.id, { available: 0, maybe: 0, unavailable: 0, noResponse: roster.size }]))
	const answers = new Map(responses
		.filter(response => roster.has(response.participant_id))
		.map(response => [`${response.time_option_id} ${response.participant_id}`, response]))
	for (const response of answers.values()) {
		const summary = summaries.get(response.time_option_id)
		if (!summary) continue
		summary[response.status]++
		summary.noResponse--
	}
	return summaries
}

/** The counts as tally segments: yes, maybe, no, then no response, without empty ones. */
export function tallySegments(summary: ResponseSummary): { outcome: ResponseOutcome; count: number }[] {
	const segments: { outcome: ResponseOutcome; count: number }[] = [
		{ outcome: 'available', count: summary.available },
		{ outcome: 'maybe', count: summary.maybe },
		{ outcome: 'unavailable', count: summary.unavailable },
		{ outcome: 'no_response', count: summary.noResponse }
	]
	return segments.filter(segment => segment.count > 0)
}

/** "2 yes, 1 maybe, 0 no, 2 no response". */
export function tallyLabel(summary: ResponseSummary): string {
	return `${summary.available} yes, ${summary.maybe} maybe, ${summary.unavailable} no, ${summary.noResponse} no response`
}

/**
 * Most yes, then most maybe, then fewest no, so a blank ranks above a conflict; then the earliest
 * start. Without summaries, the options keep their order.
 */
export function rankTimeOptions<Option extends Pick<PollTimeOption, 'id' | 'start_time'>>(
	options: readonly Option[],
	summaries: ReadonlyMap<string, ResponseSummary> | null
): Option[] {
	if (!summaries) return [...options]
	const empty: ResponseSummary = { available: 0, maybe: 0, unavailable: 0, noResponse: 0 }
	return [...options].sort((a, b) => {
		const first = summaries.get(a.id) ?? empty
		const second = summaries.get(b.id) ?? empty
		return second.available - first.available
			|| second.maybe - first.maybe
			|| first.unavailable - second.unavailable
			|| Date.parse(a.start_time) - Date.parse(b.start_time)
	})
}
