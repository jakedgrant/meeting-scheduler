# Answering a poll by swiping

A participant answers an open poll one time option at a time, on a stack of cards. Web, iOS and Android follow the same rules; this page records them and where each platform keeps them.

## The stack

Each card is one time option. Dragging it past 90 points records an answer when it is let go: right is Available, left is Unavailable and up is Maybe. Up is checked first, so a diagonal drag up and to the side records Maybe. A shorter drag springs back. The buttons under the stack, the platform's accessibility actions and, on web, the arrow keys record the same answers. **Skip for now** moves the top card to the bottom; with one card left it does nothing and announces "Last option".

Nothing is sent while cards remain. The last answer saves the whole response with one `save_availability` call, then the finished screen replaces the stack. **Undo** in the header takes back the last answer on this visit and puts its card back on top.

Leaving mid-stack keeps the answers and the order of the remaining cards on the device, keyed by poll and account, and sends nothing. The next visit on that device resumes where the participant left off. On iOS and Android the kept draft also survives signing out, like the retry it may hold. On web, where a browser is more often shared, signing out removes that account's kept drafts.

Calendar conflicts are information on the cards, never answers. See [calendar coverage](calendar-coverage.md#results).

## The finished screen

After the last card, the screen says "You filled out every time" with chips counting each answer. Coming back later it says "Your answers are in" and when they were saved, and opens **Your answers**. Each row there can be changed to any of the three answers, and a comment for the host can be added or edited.

Changes made there are a local draft until **Update response**, which sends them in one call. **Discard** drops them and sends nothing. A changed row shows what it was ("Edited · was Maybe"). Changes can continue while a save runs; only **Update response** waits for it.

## Leaving with unsaved changes

Leaving the poll with unsaved changes saves them without asking. A dark toast on the next screen says "✓ Response updated" for 8 seconds, with **Undo**, which sends the answers saved before. Undo is sent against the version the leave save made, so if the answers changed on another device in the meantime, it fails ("Couldn't undo. Try again") rather than overwriting them. On iOS and Android the next screen opens at once and the save finishes behind it; on web, the page waits for the save before it navigates. When the app goes to the background, or on web when the page is hidden or closed, the changes save without a toast. Web uses a `keepalive` request so the save outlives the page.

A leave save that fails shows "Couldn't save your changes" instead. The draft and its pending retry stay on the device for the next visit.

## Conflicts with another device

A save rejected because the answers changed elsewhere shows "Your answers changed on another device" with **Keep mine**, which saves this device's draft over the latest version, and **Use the latest**, which drops the draft. A draft kept on the device that was based on an older saved version gets the same choice when the poll opens, before anything is sent.

## Who sees what

A participant who isn't the host sees no tabs: the stack, then the finished screen, and **See group results** for the group's ranked answers. The host answers in the same stack and keeps the Results tab, where they pick the final day. Closed polls show the participant's answers read-only.

## Where it lives

| Platform | Rules | Screen |
| --- | --- | --- |
| Web | `apps/web/src/lib/swipe-poll.ts`, `availability-editor.ts`, `leave-save.ts`, `unload-save.ts` | `SwipeStack.svelte`, `FinishedAnswers.svelte`, `LeaveToast.svelte`, `routes/polls/[id]/results` |
| iOS | `Shared/Models/SwipePoll.swift`, `GroupResults.swift`, `Shared/Services/AvailabilityEditor.swift`, `LeaveSaveCenter.swift` | `SwipeCardStack.swift`, `FinishedAnswersSections.swift`, `GroupResultsView.swift` |
| Android | `models/SwipePoll.kt`, `services/LeaveSaveCenter.kt`, `ui/PollDetailModel.kt` | `SwipeCardStack.kt`, `FinishedAnswers.kt`, `GroupResultsView.kt` |

## Tests

- Web: `tests/web-swipe-poll.test.mjs` and the rendered page cases in `tests/web-availability.test.mjs`.
- iOS: `apps/mobile/Tests/SwipePollTests.swift`.
- Android: `SwipePollTest.kt`.

Gestures, haptics, VoiceOver and TalkBack need checking on a device; these tests cover the rules behind them.
