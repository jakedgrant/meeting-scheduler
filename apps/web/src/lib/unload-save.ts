import { supabaseRest } from '$lib/supabase'
import { availabilityRpcArgs } from '$lib/stores/polls'
import type { AvailabilitySave } from '$lib/availability-editor'

/**
 * Sends a save as the page closes or hides, with fetch keepalive so the browser finishes it after
 * the page is gone. The request ID is the pending save's, so the next visit's retry replays it
 * instead of saving twice.
 */
export function saveAvailabilityOnUnload(save: AvailabilitySave, accessToken: string | null) {
	try {
		const args = availabilityRpcArgs(save)
		void fetch(`${supabaseRest.url}/rest/v1/rpc/save_availability`, {
			method: 'POST',
			keepalive: true,
			headers: {
				'Content-Type': 'application/json',
				apikey: supabaseRest.key,
				Authorization: `Bearer ${accessToken ?? supabaseRest.key}`
			},
			body: JSON.stringify(args)
		}).catch(() => { /* The draft stays on the device; the next visit retries it. */ })
	} catch { /* No access any more, or no fetch: the draft stays on the device. */ }
}
