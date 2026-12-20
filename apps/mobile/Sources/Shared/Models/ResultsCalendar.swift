import Foundation

/// The Results tab's heat map: each date with options, shaded by how many people can make its
/// best time, laid out in weeks.
///
/// It ranks with the list's order, `GroupResults.ranksBefore`, so the list's first option is
/// always on one of the darkest days.
/// All-day options sit on their date in the poll's zone; timed options sit on the date they start
/// in the viewer's zone, as their times show everywhere else.
public struct ResultsCalendar: Sendable {
    /// How many can make a day's best time, as a share of everyone in the poll. The raw value
    /// matches the `heat-0` to `heat-4` colors.
    public enum Level: Int, CaseIterable, Sendable {
        /// Nobody said yes.
        case none
        /// Under 40% said yes.
        case few
        /// 40% to under 70%.
        case some
        /// 70% to under 100%.
        case most
        /// Everyone said yes.
        case everyone

        /// The level of `yes` answers out of `rosterCount` people. Integer comparisons keep the
        /// 40% and 70% edges exact.
        public init(yes: Int, of rosterCount: Int) {
            if yes <= 0 || rosterCount <= 0 {
                self = .none
            } else if yes >= rosterCount {
                self = .everyone
            } else if 5 * yes < 2 * rosterCount {
                self = .few
            } else if 10 * yes < 7 * rosterCount {
                self = .some
            } else {
                self = .most
            }
        }

        /// The yes counts that fall in this level in a poll of `rosterCount` people, or nil when
        /// none do, as with 2 people, where nobody's share is under 40%.
        public func yesCounts(of rosterCount: Int) -> ClosedRange<Int>? {
            let counts = (0...max(rosterCount, 0)).filter { Level(yes: $0, of: rosterCount) == self }
            guard let first = counts.first, let last = counts.last else { return nil }
            return first...last
        }

        /// The key's label for this level, in real counts: "None", "1 to 3", "7 or 8", "All 9".
        /// Nil when no count falls in it.
        public func keyLabel(of rosterCount: Int) -> String? {
            guard let counts = yesCounts(of: rosterCount) else { return nil }
            switch self {
            case .none:
                return String(localized: "None", comment: "Heat map key: the level where nobody said yes")
            case .everyone:
                return String(localized: "All \(rosterCount)", comment: "Heat map key: the level where everyone said yes; the number of people")
            case .few, .some, .most:
                if counts.lowerBound == counts.upperBound { return counts.lowerBound.formatted() }
                if counts.upperBound == counts.lowerBound + 1 {
                    return String(localized: "\(counts.lowerBound) or \(counts.upperBound)", comment: "Heat map key: two yes counts in a row")
                }
                return String(localized: "\(counts.lowerBound) to \(counts.upperBound)", comment: "Heat map key: a range of yes counts")
            }
        }
    }

    /// One option with the poll's counts for it.
    public struct Entry: Identifiable, Sendable {
        public let option: PollTimeOption
        public let summary: ResponseSummary
        public var id: UUID { option.id }

        public init(option: PollTimeOption, summary: ResponseSummary) {
            self.option = option
            self.summary = summary
        }
    }

    /// A date with at least one option.
    public struct Day: Identifiable, Sendable {
        public let date: CalendarDay
        /// The day's options, best first, in the list's order. Never empty.
        public let entries: [Entry]
        public let level: Level
        /// Whether the day's best option ties the poll's best on yes, maybe and no. Unlike the list,
        /// which breaks that tie by the earliest start, every tied day counts as best here, as
        /// the heat map design asks.
        public let isBest: Bool
        public var id: CalendarDay { date }
        public var best: Entry { entries[0] }

        /// Why `entry` ranks below the day's best: "2 fewer yes", "1 fewer maybe", "1 more no",
        /// or "Same count, later start". Nil for the best itself.
        public func comparison(of entry: Entry) -> String? {
            guard entry.id != best.id else { return nil }
            let top = best.summary, other = entry.summary
            if top.available > other.available {
                return String(localized: "\(top.available - other.available) fewer yes", comment: "Why a time ranks below its day's best")
            }
            if top.maybe > other.maybe {
                return String(localized: "\(top.maybe - other.maybe) fewer maybe", comment: "Why a time ranks below its day's best")
            }
            if other.unavailable > top.unavailable {
                return String(localized: "\(other.unavailable - top.unavailable) more no", comment: "Why a time ranks below its day's best")
            }
            return String(localized: "Same count, later start", comment: "Why a time ranks below its day's best when the counts tie")
        }
    }

    /// One place in a week.
    public enum Slot: Sendable {
        case options(Day)
        /// A date between the first and last options that has none.
        case noOptions(CalendarDay)
        /// A date before the first option or after the last.
        case outside(CalendarDay)
    }

    /// One line of the calendar, top to bottom.
    public enum Row: Identifiable, Sendable {
        /// The month that begins showing here, as its first date, and the next one when the week
        /// below also starts it: the first week, or the first week after folded empty weeks.
        case header(month: CalendarDay, nextMonth: CalendarDay?)
        /// Seven dates from the viewer's first weekday.
        case week(start: CalendarDay, slots: [Slot])
        /// Two or more weeks in a row with no options, folded into one line.
        case gap(start: CalendarDay, weeks: Int)

        public var id: String {
            switch self {
            case .header(let month, _): "header \(month)"
            case .week(let start, _): "week \(start)"
            case .gap(let start, _): "gap \(start)"
            }
        }
    }

    public let rosterCount: Int
    /// The weekday each week starts on, as `Calendar.firstWeekday` counts it.
    public let firstWeekday: Int
    /// Every day with options, earliest first.
    public let days: [Day]
    public let rows: [Row]
    /// The day the card shows first: the one holding the list's first option.
    public let initialDay: Day
    /// Whether anyone answered any option. Until then every day reads 0.
    public let hasAnswers: Bool
    private let daysByDate: [CalendarDay: Day]

    /// Ranks `entries` and lays them out from the viewer's first weekday in `calendar`. Nil when
    /// there are no options, or when a timed option ends on a later date than it starts in
    /// `calendar`'s zone, which no single day can show.
    public init?(entries: [Entry], rosterCount: Int, pollTimeZone: String?, calendar: Calendar) {
        let ranked = entries.sorted { GroupResults.ranksBefore(($0.option, $0.summary), ($1.option, $1.summary)) }
        var placed: [(entry: Entry, date: CalendarDay)] = []
        for entry in ranked {
            guard let date = Self.date(of: entry.option, pollTimeZone: pollTimeZone, zone: calendar.timeZone) else { return nil }
            placed.append((entry, date))
        }
        guard let top = placed.first else { return nil }
        // The list's best day needs a yes; with none there's no best to point at.
        let hasBest = top.entry.summary.available > 0
        let days = Dictionary(grouping: placed, by: \.date).map { date, group in
            let entries = group.map(\.entry)
            let best = entries[0].summary
            return Day(
                date: date,
                entries: entries,
                level: Level(yes: best.available, of: rosterCount),
                isBest: hasBest && GroupResults.rankCounts(best) == GroupResults.rankCounts(top.entry.summary))
        }
        .sorted { $0.date < $1.date }

        self.rosterCount = rosterCount
        firstWeekday = calendar.firstWeekday
        self.days = days
        daysByDate = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0) })
        initialDay = daysByDate[top.date]!
        hasAnswers = ranked.contains { $0.summary.available + $0.summary.maybe + $0.summary.unavailable > 0 }
        rows = Self.rows(days: daysByDate, from: days[0].date, through: days[days.count - 1].date, firstWeekday: calendar.firstWeekday)
    }

    /// The day with options on `date`, if any.
    public func day(on date: CalendarDay) -> Day? {
        daysByDate[date]
    }

    /// The days with the ring, earliest first.
    public var bestDays: [Day] {
        days.filter(\.isBest)
    }

    /// More than one day ties for best.
    public var hasTiedBestDays: Bool {
        bestDays.count > 1
    }

    /// The levels the key shows, with their labels: those that some yes count reaches in this poll.
    public var key: [(level: Level, label: String)] {
        Level.allCases.compactMap { level in level.keyLabel(of: rosterCount).map { (level, $0) } }
    }

    /// "Thursday, January 14. Best day. Best time 7–8:30 PM: 7 of 9 yes, 1 maybe. 2 times this day."
    public func accessibilityLabel(for day: Day, calendar: Calendar = .current, locale: Locale = .current) -> String {
        // A Gregorian date read from its first instant, so a non-Gregorian calendar names it right.
        let date = day.date.start(in: calendar.timeZone)
            .formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.wide).month(.wide).day())
        let best = day.best
        let time = best.option.isAllDay
            ? String(localized: "All day", comment: "VoiceOver, a heat map day whose best option is all day")
            : String(localized: "Best time \(TimeOptionLabel.time(of: best.option, calendar: calendar, locale: locale))", comment: "VoiceOver, a heat map day's best time")
        let counts = best.summary.maybe > 0
            ? String(localized: "\(best.summary.available) of \(rosterCount) yes, \(best.summary.maybe) maybe", comment: "VoiceOver, a heat map day's best counts")
            : String(localized: "\(best.summary.available) of \(rosterCount) yes", comment: "VoiceOver, a heat map day's best counts")
        var parts = [String(localized: "\(date).", comment: "VoiceOver, a heat map day's date as a sentence")]
        if day.isBest {
            parts.append(hasTiedBestDays
                ? String(localized: "Tied best day.", comment: "VoiceOver, one of several heat map days tied for best")
                : String(localized: "Best day.", comment: "VoiceOver, the heat map's best day"))
        }
        parts.append(String(localized: "\(time): \(counts).", comment: "VoiceOver, a heat map day's best time, then its counts"))
        if day.entries.count > 1 {
            parts.append(String(localized: "\(day.entries.count) times this day.", comment: "VoiceOver, how many options a heat map day has"))
        }
        return parts.joined(separator: " ")
    }

    /// The date `option` sits on, or nil when a timed option ends on a later date than it starts.
    /// An end at the next midnight still belongs to the start's date.
    private static func date(of option: PollTimeOption, pollTimeZone: String?, zone: TimeZone) -> CalendarDay? {
        if option.isAllDay { return option.allDayDate(pollTimeZone: pollTimeZone) }
        let start = CalendarDay(option.startTime, in: zone)
        let lastMoment = max(option.endTime.addingTimeInterval(-1), option.startTime)
        return CalendarDay(lastMoment, in: zone) == start ? start : nil
    }

    /// Weeks from the one holding `first` to the one holding `last`, a header above each week where
    /// a month begins, and runs of two or more empty weeks folded into one line.
    private static func rows(days: [CalendarDay: Day], from first: CalendarDay, through last: CalendarDay, firstWeekday: Int) -> [Row] {
        var rows: [Row] = []
        // The last month a header named.
        var shownMonth: CalendarDay?
        var emptyWeeks: [(start: CalendarDay, slots: [Slot])] = []

        func appendWeek(start: CalendarDay, slots: [Slot]) {
            let months = slots.compactMap { slot -> CalendarDay? in
                guard case .outside = slot else { return monthStart(of: slot.date) }
                return nil
            }
            var newMonths: [CalendarDay] = []
            for month in months where (shownMonth.map { month > $0 } ?? true) && !newMonths.contains(month) {
                newMonths.append(month)
            }
            // A week holds at most two months.
            if let month = newMonths.first {
                rows.append(.header(month: month, nextMonth: newMonths.dropFirst().first))
                shownMonth = newMonths.last
            }
            rows.append(.week(start: start, slots: slots))
        }

        func flushEmptyWeeks() {
            if emptyWeeks.count >= 2 {
                rows.append(.gap(start: emptyWeeks[0].start, weeks: emptyWeeks.count))
            } else {
                for week in emptyWeeks { appendWeek(start: week.start, slots: week.slots) }
            }
            emptyWeeks = []
        }

        var weekStart = first.adding(days: -((first.weekday - firstWeekday + 7) % 7))
        while weekStart <= last {
            let slots = (0..<7).map { offset -> Slot in
                let date = weekStart.adding(days: offset)
                if date < first || date > last { return .outside(date) }
                return days[date].map(Slot.options) ?? .noOptions(date)
            }
            if slots.contains(where: { $0.day != nil }) {
                flushEmptyWeeks()
                appendWeek(start: weekStart, slots: slots)
            } else {
                emptyWeeks.append((weekStart, slots))
            }
            weekStart = weekStart.adding(days: 7)
        }
        return rows
    }

    private static func monthStart(of date: CalendarDay) -> CalendarDay {
        CalendarDay(year: date.year, month: date.month, day: 1)!
    }
}

extension ResultsCalendar.Slot {
    /// The date this place stands for.
    public var date: CalendarDay {
        switch self {
        case .options(let day): day.date
        case .noOptions(let date), .outside(let date): date
        }
    }

    /// The day with options here, if any.
    public var day: ResultsCalendar.Day? {
        if case .options(let day) = self { day } else { nil }
    }
}
