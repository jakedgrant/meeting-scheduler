import EventKit
import Foundation

/// The outcome of one calendar check across the enabled sources (F16).
/// See docs/calendar-coverage.md.
public struct CalendarCheckResult: Equatable, Sendable {
    /// Options a checked source reports as busy.
    public private(set) var busyIds: Set<UUID> = []
    /// Options that are not busy but that a failed source could not cover.
    public private(set) var uncheckedIds: Set<UUID> = []
    /// The checked sources that report each busy option.
    public private(set) var busySources: [UUID: [CalendarSource]] = [:]
    public private(set) var checkedSources: [CalendarSource] = []
    public private(set) var failedSources: [CalendarSource] = []
    /// The conflict window the sources were checked with.
    public private(set) var window = ConflictWindow.none
    /// The Google Calendar busy intervals behind each busy option, earliest first. Empty when the
    /// backend predates them; Google reports no event details, only when the calendar is busy.
    public private(set) var googleBusy: [UUID: [DateInterval]] = [:]

    public static let none = CalendarCheckResult()

    public init() {}

    /// Combines per-source results: nil means the source could not be checked.
    public init(
        optionIds: Set<UUID>, sources: [(CalendarSource, Set<UUID>?)], window: ConflictWindow = .none,
        googleBusy: [UUID: [DateInterval]] = [:]
    ) {
        self.window = window
        self.googleBusy = googleBusy.filter { optionIds.contains($0.key) }
        for (source, busy) in sources {
            if let busy {
                checkedSources.append(source)
                for id in busy.intersection(optionIds) {
                    busyIds.insert(id)
                    busySources[id, default: []].append(source)
                }
            } else {
                failedSources.append(source)
            }
        }
        if !failedSources.isEmpty { uncheckedIds = optionIds.subtracting(busyIds) }
    }
}

/// A device calendar event that makes a poll option busy.
public struct CalendarConflict: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let title: String
    public let calendarName: String
    public let start: Date
    public let end: Date
    public let isAllDay: Bool

    public init(title: String, calendarName: String, start: Date, end: Date, isAllDay: Bool) {
        self.title = title
        self.calendarName = calendarName
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
    }
}

/// A period a device calendar event makes busy.
public enum DeviceBusyPeriod: Hashable, Sendable {
    /// A timed event, as instants.
    case timed(start: Date, end: Date)
    /// An all-day event from its first date to its end date (exclusive), floating in the device zone.
    case allDay(first: CalendarDay, end: CalendarDay)

    /// The busy period of an EventKit event, or nil when the event does not count as busy.
    ///
    /// Free, cancelled and declined events never count. An all-day event counts unless it has no
    /// availability or comes from a birthday or subscribed calendar, which hold birthdays and holidays.
    public static func of(
        isAllDay: Bool,
        start: Date,
        end: Date,
        availability: EKEventAvailability,
        status: EKEventStatus,
        declined: Bool,
        calendarType: EKCalendarType,
        in deviceZone: TimeZone
    ) -> DeviceBusyPeriod? {
        guard end > start, availability != .free, status != .canceled, !declined else { return nil }
        guard isAllDay else { return .timed(start: start, end: end) }
        guard availability != .notSupported, calendarType != .birthday, calendarType != .subscription else { return nil }
        // EventKit ends an all-day event at 23:59:59 on its last date; some sources use the next midnight.
        let last = CalendarDay(end.addingTimeInterval(-1), in: deviceZone)
        return .allDay(first: CalendarDay(start, in: deviceZone), end: last.adding(days: 1))
    }

    /// Option IDs that overlap any busy period, with timed options widened by `window`.
    public static func busyOptionIds(
        _ options: [PollTimeOption],
        pollTimeZone: String?,
        periods: [DeviceBusyPeriod],
        deviceZone: TimeZone,
        window: ConflictWindow
    ) -> Set<UUID> {
        Set(options.filter { option in
            periods.contains {
                $0.overlaps(option, pollTimeZone: pollTimeZone, deviceZone: deviceZone, window: window)
            }
        }.map(\.id))
    }

    /// Whether this period overlaps the option, with a timed option widened by `window`.
    ///
    /// All-day options and all-day events compare calendar dates; otherwise an all-day event covers
    /// its dates in the device zone and an all-day option covers its stored interval. All-day
    /// options are never widened.
    public func overlaps(
        _ option: PollTimeOption, pollTimeZone: String?, deviceZone: TimeZone, window: ConflictWindow
    ) -> Bool {
        let interval = window.widened(option)
        switch self {
        case let .allDay(first, end) where option.isAllDay:
            let date = option.allDayDate(pollTimeZone: pollTimeZone)
            return first <= date && date < end
        case let .allDay(first, end):
            return first.start(in: deviceZone) < interval.end && end.start(in: deviceZone) > interval.start
        case let .timed(start, end):
            return start < interval.end && end > interval.start
        }
    }
}
