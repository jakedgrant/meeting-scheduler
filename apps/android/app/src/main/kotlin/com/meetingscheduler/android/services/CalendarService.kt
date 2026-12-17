package com.meetingscheduler.android.services

import android.Manifest
import android.app.Application
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.content.pm.PackageManager
import android.database.Cursor
import android.provider.CalendarContract
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.preferencesDataStore
import com.meetingscheduler.android.models.BusyInterval
import com.meetingscheduler.android.models.CalendarCheck
import com.meetingscheduler.android.models.CalendarConflict
import com.meetingscheduler.android.models.ConflictWindow
import com.meetingscheduler.android.models.DeviceBusyPeriod
import com.meetingscheduler.android.models.PollTimeOption
import io.github.jan.supabase.functions.functions
import io.ktor.client.statement.bodyAsText
import io.ktor.client.request.setBody
import io.ktor.http.contentType
import io.ktor.http.isSuccess
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.flow.firstOrNull
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.datetime.Instant
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

enum class CalendarSource {
    APPLE_CALENDAR,
    GOOGLE_CALENDAR
}

private val Context.dataStore: DataStore<Preferences> by preferencesDataStore(name = "calendar_settings")

/**
 * Process-lifetime calendar state (F13). [context] is the Application, so the service never
 * holds an Activity; [scope] is the application scope.
 */
class CalendarService(
    private val context: Application?,
    private val authService: AuthService,
    private val scope: CoroutineScope,
    private val supabase: io.github.jan.supabase.SupabaseClient,
    private val connectionTransport: (suspend (String, String?) -> String)? = null,
    private val readDevicePreference: (suspend (String) -> Boolean)? = null,
    private val writeDevicePreference: (suspend (String, Boolean) -> Unit)? = null,
    private val readPermission: (() -> Boolean)? = null,
    private val readDeviceConflicts: (suspend (List<PollTimeOption>, String, ConflictWindow) -> Set<String>)? = null,
) : PollDetailCalendar, SettingsCalendar {
    private val json = Json { ignoreUnknownKeys = true }
    private var connectionGeneration = 0
    override var calendarError by mutableStateOf<String?>(null)
        private set
    override var googleCalendarAccountEmail by mutableStateOf<String?>(null)
        private set

    override var hasCalendarPermission by mutableStateOf(false)
        private set
    override var appleCalendarEnabled by mutableStateOf(false)
        private set
    override var googleCalendarEnabled by mutableStateOf(false)
        private set
    override val isCalendarConnected: Boolean get() = appleCalendarEnabled || googleCalendarEnabled
    override var googleCalendarLoading by mutableStateOf(false)
        private set

    val isEnabled: Boolean
        get() = appleCalendarEnabled || googleCalendarEnabled

    override val conflictWindow: ConflictWindow
        get() = authService.profile?.conflictWindow ?: ConflictWindow.NONE

    init {
        updatePermissionStatus()
        // AppContainer starts account preferences after constructing all services.
    }

    // MARK: - Permission Management

    private fun updatePermissionStatus() {
        readPermission?.let { hasCalendarPermission = it(); return }
        val application = context ?: return
        hasCalendarPermission = ContextCompat.checkSelfPermission(
            application,
            Manifest.permission.READ_CALENDAR
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun checkPermission(): Boolean {
        updatePermissionStatus()
        return hasCalendarPermission
    }

    // MARK: - Settings Persistence

    private var preferenceJob: kotlinx.coroutines.Job? = null
    private var refreshJob: kotlinx.coroutines.Job? = null
    fun resetSession() {
        preferenceJob?.cancel()
        refreshJob?.cancel()
        resetGoogleCalendarState()
        appleCalendarEnabled = false
        val id = authService.currentUser?.id ?: return
        val session = authService.identityGeneration
        preferenceJob = scope.launch {
            try {
                val enabled = readDevicePreference?.invoke(id) ?: context?.dataStore?.data?.firstOrNull()?.get(booleanPreferencesKey("appleCalendarEnabled:$id")) ?: false
                if (authService.isCurrent(id, session)) appleCalendarEnabled = enabled && hasCalendarPermission
            } catch (cancelled: CancellationException) { throw cancelled }
            catch (_: Exception) {
                if (authService.isCurrent(id, session)) calendarError = "Device calendar preferences could not be loaded."
            }
        }
        refreshJob = scope.launch { refreshGoogleCalendarConnection() }
    }

    override suspend fun setAppleCalendarEnabled(enabled: Boolean) {
        val id = authService.currentUser?.id ?: return
        val session = authService.identityGeneration
        val allowed = enabled && hasCalendarPermission
        appleCalendarEnabled = allowed
        // Captured account key is intentional: old writes cannot change B's preference.
        try {
            if (writeDevicePreference != null) writeDevicePreference.invoke(id, allowed)
            else context?.dataStore?.edit { it[booleanPreferencesKey("appleCalendarEnabled:$id")] = allowed }
        } catch (error: Exception) {
            if (!authService.isCurrent(id, session)) throw CancellationException("Account changed")
            throw error
        }
    }

    fun resetGoogleCalendarState() {
        connectionGeneration++
        googleCalendarEnabled = false
        googleCalendarLoading = false
        calendarError = null
        googleCalendarAccountEmail = null
    }

    private suspend fun invokeOwned(function: String, body: kotlinx.serialization.json.JsonObject, credential: String): io.ktor.client.statement.HttpResponse =
        supabase.functions.invoke(function) {
            // The SDK's body+Headers overload appends Authorization; use assignment
            // after its default auth header to guarantee exactly one captured token.
            headers[io.ktor.http.HttpHeaders.Authorization] = "Bearer $credential"
            contentType(io.ktor.http.ContentType.Application.Json)
            setBody(body.toString())
        }

    private data class RequestOwner(val id: String, val session: Long, val generation: Int, val credential: String)
    private fun captureOwner(): RequestOwner? {
        val id = authService.currentUser?.id ?: return null
        val credential = authService.currentSession?.accessToken ?: return null
        return RequestOwner(id, authService.identityGeneration, connectionGeneration, credential)
    }
    private fun isCurrent(owner: RequestOwner) = authService.isCurrent(owner.id, owner.session) && owner.generation == connectionGeneration
    private suspend fun connection(owner: RequestOwner, action: String, target: String? = null): String {
        if (!isCurrent(owner)) throw CancellationException("Account changed before calendar dispatch")
        connectionTransport?.let { return it(action, target) }
        val credential = owner.credential
        val response = invokeOwned("calendar-connection", buildJsonObject {
            put("action", action)
            target?.let { put("target", it) }
        }, credential)
        if (!response.status.isSuccess()) throw IllegalStateException("Calendar request failed")
        return response.bodyAsText()
    }

    override suspend fun refreshGoogleCalendarConnection() {
        if (googleCalendarLoading) return
        val userId = authService.currentUser?.id ?: run { resetGoogleCalendarState(); return }
        val session = authService.identityGeneration
        val generation = connectionGeneration
        val owner = captureOwner() ?: return
        try {
            val status = json.decodeFromString<ConnectionStatus>(connection(owner, "status"))
            if (!authService.isCurrent(userId, session) || generation != connectionGeneration) return
            googleCalendarEnabled = status.connected
            googleCalendarAccountEmail = status.accountEmail
            calendarError = when {
                status.revocationPending -> "Disconnected. Google access revocation is being retried."
                status.requiresReconnect -> "Reconnect Google Calendar in Settings."
                else -> null
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (!authService.isCurrent(userId, session) || generation != connectionGeneration) return
            googleCalendarEnabled = false
            googleCalendarAccountEmail = null
            calendarError = "Google Calendar connection could not be checked."
        }
    }

    override suspend fun setGoogleCalendarEnabled(enabled: Boolean) {
        val userId = authService.currentUser?.id ?: return
        connectionGeneration++
        val session = authService.identityGeneration
        val generation = connectionGeneration
        val owner = captureOwner() ?: return
        googleCalendarLoading = true
        calendarError = null
        try {
            if (!enabled) {
                val status = json.decodeFromString<ConnectionStatus>(connection(owner, "disconnect"))
                if (!authService.isCurrent(userId, session) || generation != connectionGeneration) return
                googleCalendarEnabled = status.connected
                googleCalendarAccountEmail = status.accountEmail
                if (status.revocationPending) calendarError = "Disconnected. Google access revocation is being retried."
                return
            }
            val status = json.decodeFromString<ConnectionStatus>(connection(owner, "status"))
            if (!authService.isCurrent(userId, session) || generation != connectionGeneration) return
            googleCalendarEnabled = status.connected
            googleCalendarAccountEmail = status.accountEmail
            if (googleCalendarEnabled) return
            val start = json.decodeFromString<AuthorizationStart>(connection(owner, "start", "android"))
            if (!authService.isCurrent(userId, session) || generation != connectionGeneration) return
            val uri = Uri.parse(start.authorizationURL)
            if (uri.scheme != "https" || uri.host != "accounts.google.com" || uri.path != "/o/oauth2/v2/auth") {
                throw IllegalStateException("Invalid calendar authorization URL")
            }
            context?.startActivity(Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (error: CancellationException) {
            throw error
        } catch (error: Exception) {
            if (authService.isCurrent(userId, session) && generation == connectionGeneration) {
                calendarError = "Google Calendar could not be updated. Try again."
            }
        } finally {
            if (authService.isCurrent(userId, session) && generation == connectionGeneration) googleCalendarLoading = false
        }
    }

    /**
     * Checks every option against the enabled sources (F16; see docs/calendar-coverage.md).
     * Google uses one bounded backend call; no provider tokens reach Android. A source that
     * cannot be checked leaves its options unchecked rather than conflict-free. Timed options are
     * widened by the account's [conflictWindow].
     */
    override suspend fun checkPollConflicts(options: List<PollTimeOption>, pollTimeZone: String, window: ConflictWindow): CalendarCheck {
        if (options.isEmpty()) return CalendarCheck.NONE
        val owner = captureOwner() ?: return CalendarCheck.NONE
        val sources = mutableListOf<Pair<CalendarSource, Set<String>?>>()
        var deviceEvents = emptyMap<String, List<CalendarConflict>>()
        if (appleCalendarEnabled) {
            val events = try {
                readDeviceConflicts?.invoke(options, pollTimeZone, window)?.associateWith { emptyList<CalendarConflict>() }
                    ?: withContext(Dispatchers.IO) { readDeviceEvents(options, pollTimeZone, window) }
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                null
            }
            if (!isCurrent(owner)) return CalendarCheck.NONE
            deviceEvents = events.orEmpty()
            sources += CalendarSource.APPLE_CALENDAR to events?.keys
        }
        var googleBusy = emptyMap<String, List<BusyInterval>>()
        if (googleCalendarEnabled) {
            val busy = try {
                val response = invokeOwned("check-calendar-conflicts", conflictRequest(options, window), owner.credential)
                if (!response.status.isSuccess()) throw IllegalStateException("Calendar coverage unknown")
                val result = json.decodeFromString<ConflictResponse>(response.bodyAsText())
                // An unrecognized coverage cannot be labelled honestly, so it counts as unchecked.
                if (!result.success || result.coverage != "primary") throw IllegalStateException("Calendar coverage unknown")
                googleBusy = result.intervals()
                result.conflictingIds.toSet()
            } catch (error: CancellationException) {
                throw error
            } catch (error: Exception) {
                null
            }
            if (!isCurrent(owner)) return CalendarCheck.NONE
            sources += CalendarSource.GOOGLE_CALENDAR to busy
        }
        val ids = options.map { it.id }.toSet()
        return CalendarCheck.combine(ids, sources, window)
            .copy(events = deviceEvents, googleBusy = googleBusy.filterKeys { it in ids })
    }

    /** One Instances query (recurrences expanded) across every device calendar: the events behind each busy option. */
    private fun readDeviceEvents(options: List<PollTimeOption>, pollTimeZone: String, window: ConflictWindow): Map<String, List<CalendarConflict>> {
        if (!hasCalendarPermission) throw IllegalStateException("Calendar permission missing")
        val contentResolver: ContentResolver = context?.contentResolver ?: throw IllegalStateException("No calendar provider")
        // All-day instances are stored at UTC midnights and match by date, so pad the window.
        val padding = 2 * 86_400_000L
        val begin = options.minOf { it.startTime }.toEpochMilliseconds() - padding
        val end = options.maxOf { it.endTime }.toEpochMilliseconds() + padding
        val projection = arrayOf(
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Events.ALL_DAY,
            CalendarContract.Events.AVAILABILITY,
            CalendarContract.Events.STATUS,
            CalendarContract.Events.SELF_ATTENDEE_STATUS,
            CalendarContract.Events.TITLE,
            CalendarContract.Events.CALENDAR_DISPLAY_NAME,
        )
        val cursor: Cursor = CalendarContract.Instances.query(contentResolver, projection, begin, end)
            ?: throw IllegalStateException("Calendar query failed")
        val deviceZone = kotlinx.datetime.TimeZone.currentSystemDefault()
        val events = mutableMapOf<String, MutableList<CalendarConflict>>()
        cursor.use {
            while (it.moveToNext()) {
                val allDay = it.getInt(2) == 1
                val eventBegin = Instant.fromEpochMilliseconds(it.getLong(0))
                val eventEnd = Instant.fromEpochMilliseconds(it.getLong(1))
                val period = DeviceBusyPeriod.of(
                    allDay = allDay,
                    begin = eventBegin,
                    end = eventEnd,
                    free = it.getInt(3) == CalendarContract.Events.AVAILABILITY_FREE,
                    cancelled = it.getInt(4) == CalendarContract.Events.STATUS_CANCELED,
                    declined = it.getInt(5) == CalendarContract.Attendees.ATTENDEE_STATUS_DECLINED,
                ) ?: continue
                val event = CalendarConflict(it.getString(6).orEmpty(), it.getString(7).orEmpty(), eventBegin, eventEnd, allDay)
                DeviceBusyPeriod.busyOptionIds(options, pollTimeZone, listOf(period), deviceZone, window).forEach { id ->
                    events.getOrPut(id) { mutableListOf() } += event
                }
            }
        }
        return events
    }
}

@Serializable
private data class ConnectionStatus(val connected: Boolean, val accountEmail: String?,
    val requiresReconnect: Boolean, val revocationPending: Boolean)
@Serializable
private data class AuthorizationStart(val authorizationURL: String)
/**
 * The `check-calendar-conflicts` body. No window sends no field, so a backend that predates it
 * still answers the overlap-only check; all-day options are marked so they are never widened.
 */
internal fun conflictRequest(options: List<PollTimeOption>, window: ConflictWindow) = buildJsonObject {
    put("timeOptions", kotlinx.serialization.json.buildJsonArray {
        options.forEach { option ->
            add(buildJsonObject {
                put("id", option.id)
                put("start_time", option.startTime.toString())
                put("end_time", option.endTime.toString())
                if (option.isAllDay) put("all_day", true)
            })
        }
    })
    if (window != ConflictWindow.NONE) put("conflictWindowMinutes", window.minutes)
}

@Serializable
private data class ConflictResponse(
    val success: Boolean,
    val coverage: String,
    val conflictingIds: List<String>,
    /** The free/busy intervals behind each busy option; absent from older backends. */
    val busyByOption: Map<String, List<ConflictInterval>> = emptyMap(),
) {
    /** The intervals by option, earliest first, skipping any the app can't read. */
    fun intervals(): Map<String, List<BusyInterval>> = busyByOption.mapValues { (_, values) ->
        values.mapNotNull { value ->
            val start = runCatching { Instant.parse(value.start) }.getOrNull() ?: return@mapNotNull null
            val end = runCatching { Instant.parse(value.end) }.getOrNull() ?: return@mapNotNull null
            BusyInterval(start, end).takeIf { start <= end }
        }.sortedBy { it.start }
    }.filterValues { it.isNotEmpty() }
}

@Serializable
private data class ConflictInterval(val start: String, val end: String)
