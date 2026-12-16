import Foundation

/// How far before and after a timed poll option a calendar event still counts as a conflict.
///
/// The choices are 15-minute steps up to 3 hours. Stored per account in
/// `profiles.conflict_window_minutes`, whose check constraint holds these same choices, so every
/// device applies the same window. All-day options are calendar dates and are never widened. See
/// docs/calendar-coverage.md.
public enum ConflictWindow: Int, CaseIterable, Codable, Identifiable, Sendable {
    case none = 0
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case fortyFiveMinutes = 45
    case oneHour = 60
    case oneHourFifteenMinutes = 75
    case oneHourThirtyMinutes = 90
    case oneHourFortyFiveMinutes = 105
    case twoHours = 120
    case twoHoursFifteenMinutes = 135
    case twoHoursThirtyMinutes = 150
    case twoHoursFortyFiveMinutes = 165
    case threeHours = 180

    public var id: Int { rawValue }

    public var minutes: Int { rawValue }

    /// The window as a time interval on each side of an option.
    public var interval: TimeInterval { TimeInterval(rawValue * 60) }

    /// "None", or the window as a duration such as "1 hour, 15 minutes".
    public var label: String {
        guard self != .none else {
            return String(localized: "None", comment: "Calendar conflict window: only overlapping events conflict")
        }
        return Duration.seconds(interval).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    /// The instants a timed option conflicts across: its interval widened on both sides.
    func widened(_ option: PollTimeOption) -> (start: Date, end: Date) {
        let padding = option.isAllDay ? 0 : interval
        return (option.startTime.addingTimeInterval(-padding), option.endTime.addingTimeInterval(padding))
    }
}
