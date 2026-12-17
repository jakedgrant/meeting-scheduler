package com.meetingscheduler.android.services

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.meetingscheduler.android.models.AvailabilityDraft
import com.meetingscheduler.android.models.AvailabilitySaveRequest
import com.meetingscheduler.android.models.AvailabilitySaveSession
import com.meetingscheduler.android.models.AvailabilitySnapshot
import com.meetingscheduler.android.models.AvailabilityVersionConflict
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * A save started as the participant left the poll screen with unsaved changes. It runs on the
 * screen's own save session, so the session records the result even after the screen is gone.
 */
class LeaveSave(
    val session: AvailabilitySaveSession,
    val draft: AvailabilityDraft,
    /** What was saved before, for Undo to put back. */
    val previous: AvailabilitySnapshot,
    val send: suspend (AvailabilitySaveRequest) -> AvailabilitySnapshot,
    /** Whether the account that left is still signed in, so a late result isn't shown to another. */
    val isCurrent: () -> Boolean,
    /**
     * Tells the poll screen's model how the save, or its Undo, ended: the version now saved, or
     * the failure. The model may still be on the back stack, as under Group results.
     */
    val onSettled: (Result<AvailabilitySnapshot>) -> Unit = {},
)

/**
 * Finishes saves the poll screen started as it closed, and shows how they went in a toast on
 * whatever screen comes next. Leaving never asks; Undo puts the earlier answers back.
 */
class LeaveSaveCenter(private val scope: CoroutineScope) {
    sealed interface Toast {
        /** "Response updated", with Undo. */
        data object Updated : Toast
        /** The Undo went through. */
        data object Undone : Toast
        /** The save failed; the retry stays on the device for the next visit. */
        data object Failed : Toast
        /** The Undo failed; Undo stays available to try again. */
        data object UndoFailed : Toast
    }

    companion object {
        const val UPDATED_MILLIS = 8_000L
        const val UNDONE_MILLIS = 2_000L
    }

    var toast by mutableStateOf<Toast?>(null)
        private set
    /** Bumped by every toast, so the host restarts its timer even for a repeated toast. */
    var toastId by mutableIntStateOf(0)
        private set
    var isUndoing by mutableStateOf(false)
        private set
    /** Bumped when a leave save or its Undo saves, so screens showing the group's answers fetch them again. */
    var savedCount by mutableIntStateOf(0)
        private set
    private var undoable: LeaveSave? = null

    /** Sends the save. With [announces] false, as when the app goes to the background, it saves without a toast. */
    fun finish(save: LeaveSave, announces: Boolean = true): Job = scope.launch {
        // The account that left signed out first: its retry waits on the device for its next visit.
        if (!save.isCurrent()) return@launch save.onSettled(Result.failure(CancellationException("Account changed")))
        try {
            val saved = save.session.save(save.draft, save.isCurrent, save.send)
            // Before onSettled, which keeps any edit made meanwhile as the new draft.
            save.session.keepDraft(null, null)
            save.onSettled(Result.success(saved))
            savedCount += 1
            if (announces && save.isCurrent()) {
                undoable = save
                show(Toast.Updated)
            }
        } catch (error: CancellationException) {
            // The account changed after sending; the screen must not stay "saving".
            save.onSettled(Result.failure(error))
            throw error
        } catch (error: Exception) {
            if (error is AvailabilityVersionConflict) save.session.dropRefusedSave()
            save.onSettled(Result.failure(error))
            if (announces && save.isCurrent()) {
                undoable = null
                show(Toast.Failed)
            }
        }
    }

    /** Sends the answers saved before the last leave save, on top of it. */
    fun undo(): Job? {
        val save = undoable ?: return null
        if (isUndoing) return null
        if (!save.isCurrent()) {
            dismissAll()
            return null
        }
        isUndoing = true
        val previous = AvailabilityDraft(
            save.previous.responses.associate { it.timeOptionId to it.status }, save.previous.comment)
        return scope.launch {
            try {
                val restored = save.session.save(previous, save.isCurrent, save.send)
                save.session.keepDraft(null, null)
                save.onSettled(Result.success(restored))
                undoable = null
                savedCount += 1
                show(Toast.Undone)
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                show(Toast.UndoFailed)
            } finally {
                isUndoing = false
            }
        }
    }

    /** Hides the toast whose id is [id], leaving a newer one alone. */
    fun dismiss(id: Int) {
        if (id != toastId) return
        toast = null
        if (!isUndoing) undoable = null
    }

    /** Hides the toast for good, as when the participant starts changing answers again. */
    fun dismissAll() {
        if (isUndoing) return
        toast = null
        undoable = null
    }

    private fun show(value: Toast) {
        toast = value
        toastId += 1
    }
}
