<script lang="ts">
	import { onMount } from 'svelte';
	import { pollLink } from '$lib/poll-flow';

	let { title, shareCode }: { title: string; shareCode: string } = $props();

	let origin = $state('');
	let qr = $state('');
	let status = $state('');
	const link = $derived(pollLink(origin, shareCode));
	const canShare = $derived(typeof navigator !== 'undefined' && typeof navigator.share === 'function');

	onMount(() => { origin = window.location.origin; });
	$effect(() => {
		if (!origin) return;
		let current = true;
		// Loaded on demand: the code is only needed once the poll exists.
		import('qrcode').then(({ default: QRCode }) => QRCode.toDataURL(link, { margin: 1, width: 320, errorCorrectionLevel: 'M' }))
			.then(url => { if (current) qr = url; })
			.catch(() => { if (current) status = 'The QR code could not be drawn. Share the link instead.'; });
		return () => { current = false; };
	});

	async function copy(text: string, what: string) {
		try {
			await navigator.clipboard.writeText(text);
			status = `${what} copied.`;
		} catch {
			status = `Copying is not available here. Select the ${what.toLowerCase()} and copy it manually.`;
		}
	}

	async function shareLink() {
		if (!canShare) { await copy(link, 'Link'); return; }
		try { await navigator.share({ title, url: link }); }
		catch (error) {
			if ((error as DOMException)?.name !== 'AbortError') await copy(link, 'Link');
		}
	}

	function download() {
		const anchor = document.createElement('a');
		anchor.href = qr;
		anchor.download = 'poll-qr-code.png';
		anchor.click();
	}

	async function shareQr() {
		try {
			const blob = await (await fetch(qr)).blob();
			const file = new File([blob], 'poll-qr-code.png', { type: 'image/png' });
			if (navigator.canShare?.({ files: [file] })) { await navigator.share({ files: [file], title }); return; }
		} catch (error) {
			if ((error as DOMException)?.name === 'AbortError') return;
		}
		download();
		status = 'QR code downloaded.';
	}
</script>

<section class="card share">
	<h2>{title}</h2>
	<button type="button" class="btn primary share-link" onclick={shareLink} disabled={!origin}>
		<svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M12 15V3M7.5 7.5L12 3l4.5 4.5M5 12v7a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-7" /></svg>
		Share link
	</button>
	<div class="link-row">
		<label class="visually-hidden" for="poll-link">Poll link</label>
		<input id="poll-link" readonly value={link} onfocus={event => event.currentTarget.select()} />
		<button type="button" class="btn secondary" onclick={() => copy(link, 'Link')} disabled={!origin}>Copy</button>
	</div>
	<div class="code-row">
		{#if qr}
			<img class="qr" src={qr} alt={`QR code that opens ${title}`} width="96" height="96" />
		{:else}
			<div class="qr placeholder" aria-hidden="true"></div>
		{/if}
		<div class="code-text">
			<p class="note">Or share the code</p>
			<p class="code" aria-label={`Share code ${shareCode.split('').join(' ')}`} role="img">{shareCode}</p>
			<p class="note">Handy at club meetings: put the QR code on a slide.</p>
		</div>
	</div>
	<div class="row">
		<button type="button" class="btn quiet" onclick={() => copy(shareCode, 'Share code')}>Copy code</button>
		<button type="button" class="btn quiet" onclick={download} disabled={!qr}>Save QR code</button>
		<button type="button" class="btn quiet" onclick={shareQr} disabled={!qr}>Share QR code</button>
	</div>
</section>

<p class="status" role="status" aria-live="polite">{status}</p>

<style>
	.share { padding: 18px; display: flex; flex-direction: column; gap: 14px; }
	h2 { margin: 0; font-size: 1.1875rem; overflow-wrap: anywhere; }
	.share-link { width: 100%; min-height: 52px; }
	.link-row { display: flex; gap: 8px; }
	.link-row input { flex: 1; min-width: 0; min-height: 48px; background: var(--mf-paper); }
	.link-row .btn { min-height: 48px; }
	.code-row { display: flex; align-items: center; gap: 16px; padding-top: 14px; border-top: 1px solid var(--mf-line); }
	.code-text { display: flex; flex-direction: column; gap: 4px; min-width: 0; }
	.code-text p { margin: 0; }
	.code { font: 800 1.875rem/1.1 var(--mf-font-display); letter-spacing: 0.14em; }
	.note { font-size: 0.8125rem; color: var(--mf-muted); }
	/* A QR code stays dark on white in dark mode, so cameras can read it. */
	.qr { flex-shrink: 0; background: white; width: 96px; height: 96px; border: 1px solid var(--mf-line); border-radius: 10px; padding: 6px; box-sizing: content-box; }
	.placeholder { background: var(--mf-sunken); }
	.row { display: flex; flex-wrap: wrap; gap: 4px; margin: -6px -8px -8px; }
	.row .btn { min-height: 44px; padding: 0 10px; font-size: 0.875rem; }
	.status { min-height: 1.25rem; margin: 0.5rem 0.5rem 0; font-size: 0.875rem; color: var(--mf-ink); }
</style>
