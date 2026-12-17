package com.meetingscheduler.android.ui

import com.meetingscheduler.android.services.LeaveSaveCenter
import kotlin.time.Clock

/**
 * What the poll screens take from `AppContainer` besides the services: the clock their models
 * read, where each account's creation draft is kept, and the center that finishes saves made on
 * leaving a poll, which outlives every screen.
 */
class PollScreenEnvironment(
    val clock: Clock,
    val creationStore: (accountId: String?) -> PollCreationStore,
    val leaveSaves: LeaveSaveCenter,
)
