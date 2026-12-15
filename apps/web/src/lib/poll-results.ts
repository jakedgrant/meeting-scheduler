import type { PollParticipant } from './supabase'
import type { ResponseSummary } from './response-summary'
import { ANONYMOUS } from './onboarding'

type Named = Pick<PollParticipant, 'anonymous_name'> & { profiles?: { display_name: string | null } | null }

/** The name a participant shows under: their profile name, the name they joined with, or Anonymous. */
export function participantName(participant: Named): string {
	return participant.profiles?.display_name || participant.anonymous_name || ANONYMOUS
}

/**
 * The option the results call the best day: the first ranked option, as long as someone can make
 * it. With no yes anywhere there is no best day to point at.
 */
export function bestOptionId(
	ranked: readonly { id: string }[],
	summaries: ReadonlyMap<string, ResponseSummary> | null
): string | null {
	const first = ranked[0]
	if (!first || !summaries) return null
	return (summaries.get(first.id)?.available ?? 0) > 0 ? first.id : null
}

/**
 * Everyone who said yes to each option, by option id, in roster order. A participant's last
 * answer to an option wins, and answers from anyone not in the roster are ignored.
 */
export function yesNamesByOption(
	participants: readonly (Named & Pick<PollParticipant, 'id'>)[],
	responses: readonly { participant_id: string; time_option_id: string; status: string }[]
): Map<string, string[]> {
	const answers = new Map<string, string>()
	for (const response of responses) answers.set(`${response.time_option_id}:${response.participant_id}`, response.status)
	const options = new Set(responses.map(response => response.time_option_id))
	const names = new Map<string, string[]>()
	for (const option of options) {
		const yes = participants.filter(participant => answers.get(`${option}:${participant.id}`) === 'available')
		if (yes.length > 0) names.set(option, yes.map(participantName))
	}
	return names
}

/** How many ranked options the Results tab shows before folding the rest behind a disclosure. */
export const LEADING_OPTION_COUNT = 4

/** The disclosure under the leading results: "Show 3 more", or "Show fewer" once open. */
export function moreOptionsLabel(hiddenCount: number, expanded: boolean): string {
	return expanded ? 'Show fewer' : `Show ${hiddenCount} more`
}

/** "6 yes · 1 maybe · 0 no". */
export function countsLabel(summary: ResponseSummary): string {
	return `${summary.available} yes · ${summary.maybe} maybe · ${summary.unavailable} no`
}

/**
 * "Still waiting on Sam and Priya", for the participants who have not sent answers yet. Past three
 * names the rest are counted, so the line stays short. Null once everyone has answered.
 */
export function waitingLine(participants: readonly (Named & Pick<PollParticipant, 'submitted_at'>)[]): string | null {
	const names = participants.filter(participant => participant.submitted_at == null).map(participantName)
	if (names.length === 0) return null
	const shown = names.length > 3 ? [...names.slice(0, 2), `${names.length - 2} others`] : names
	return `Still waiting on ${new Intl.ListFormat('en-US', { type: 'conjunction' }).format(shown)}`
}

/** "7 of 9 answered", counting the participants who have sent answers. */
export function answeredLabel(participants: readonly Pick<PollParticipant, 'submitted_at'>[]): string {
	const answered = participants.filter(participant => participant.submitted_at != null).length
	return `${answered} of ${participants.length} answered`
}
