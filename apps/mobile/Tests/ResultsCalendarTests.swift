import Foundation
import Shared
import Testing

@Suite("Results calendar")
struct ResultsCalendarTests {
    private typealias Level = ResultsCalendar.Level

    private let pollId = UUID()
    private let chicago = TimeZone(identifier: "America/Chicago")!
    /// Sunday-first, in Chicago. January 1, 2027 is a Friday.
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        calendar.firstWeekday = 1
        return calendar
    }()

    private func day(_ month: Int, _ day: Int) -> CalendarDay {
        CalendarDay(year: 2027, month: month, day: day)!
    }

    /// A timed option on a Chicago date, from `hour` for `hours`.
    private func timed(_ date: CalendarDay, at hour: Int, minute: Int = 0, hours: Double = 1.5) -> PollTimeOption {
        let start = try! date.instant(hour: hour, minute: minute, in: chicago)
        return PollTimeOption(pollId: pollId, startTime: start, endTime: start.addingTimeInterval(hours * 3600))
    }

    private func allDay(_ date: CalendarDay) -> PollTimeOption {
        let interval = date.allDayInterval(in: chicago)
        return PollTimeOption(pollId: pollId, startTime: interval.start, endTime: interval.end, isAllDay: true)
    }

    /// Counts out of nine; whoever is left over didn't answer.
    private func entry(_ option: PollTimeOption, yes: Int, maybe: Int = 0, no: Int = 0, of roster: Int = 9) -> ResultsCalendar.Entry {
        .init(option: option, summary: ResponseSummary(available: yes, maybe: maybe, unavailable: no, noResponse: roster - yes - maybe - no))
    }

    private func make(_ entries: [ResultsCalendar.Entry], roster: Int = 9, calendar: Calendar? = nil) -> ResultsCalendar? {
        ResultsCalendar(entries: entries, rosterCount: roster, pollTimeZone: chicago.identifier, calendar: calendar ?? self.calendar)
    }

    // MARK: Levels

    @Test func levelsForNinePeopleBreakAtFortyAndSeventyPercent() {
        let levels = [0, 1, 3, 4, 6, 7, 8, 9].map { Level(yes: $0, of: 9) }
        #expect(levels == [.none, .few, .few, .some, .some, .most, .most, .everyone])
    }

    @Test func theKeyNamesRealCountsForThePoll() {
        #expect(Level.allCases.map { $0.keyLabel(of: 9) } == ["None", "1 to 3", "4 to 6", "7 or 8", "All 9"])
    }

    @Test func theKeyLeavesOutLevelsNoCountReaches() throws {
        // With two people, one yes is half: no count is under 40% or in the 70s.
        let poll = try #require(make([entry(timed(day(1, 5), at: 19), yes: 1, of: 2)], roster: 2))
        #expect(poll.key.map(\.level) == [.none, .some, .everyone])
        #expect(Level.some.keyLabel(of: 2) == "1")
        #expect(Level.few.keyLabel(of: 2) == nil)
    }

    @Test func nobodyInThePollMeansLevelZero() {
        #expect(Level(yes: 0, of: 0) == .none)
    }

    // MARK: Days

    @Test func aDayTakesItsBestOptionAndKeepsTheListOrder() throws {
        let seven = timed(day(1, 14), at: 19)
        let eight = timed(day(1, 14), at: 20)
        let poll = try #require(make([entry(eight, yes: 5, maybe: 2, no: 1), entry(seven, yes: 7, maybe: 1)]))

        let thursday = try #require(poll.day(on: day(1, 14)))
        #expect(thursday.entries.map(\.option.id) == [seven.id, eight.id])
        #expect(thursday.level == .most)
        #expect(thursday.isBest)
        #expect(poll.initialDay.date == day(1, 14))
        #expect(thursday.comparison(of: thursday.entries[0]) == nil)
        #expect(thursday.comparison(of: thursday.entries[1]) == "2 fewer yes")
    }

    @Test func aLowerTimeSaysWhyItRanksLower() throws {
        let best = timed(day(1, 21), at: 19)
        let fewerMaybe = timed(day(1, 21), at: 18)
        let moreNo = timed(day(1, 21), at: 17)
        let later = timed(day(1, 21), at: 20)
        let poll = try #require(make([
            entry(best, yes: 6, maybe: 2), entry(fewerMaybe, yes: 6, maybe: 1),
            entry(moreNo, yes: 6, maybe: 2, no: 1), entry(later, yes: 6, maybe: 2),
        ]))
        let tuesday = try #require(poll.day(on: day(1, 21)))
        #expect(tuesday.best.option.id == best.id)
        #expect(tuesday.entries.dropFirst().map { tuesday.comparison(of: $0) }
            == ["Same count, later start", "1 more no", "1 fewer maybe"])
    }

    @Test func daysThatTieTheBestOnYesMaybeAndNoAllGetTheRing() throws {
        let poll = try #require(make([
            entry(timed(day(1, 12), at: 19), yes: 6, maybe: 1, no: 1),
            entry(timed(day(1, 19), at: 19), yes: 6, maybe: 1, no: 1),
            // Same yes and maybe, one more no: second.
            entry(timed(day(1, 26), at: 19), yes: 6, maybe: 1, no: 2),
        ]))
        #expect(poll.bestDays.map(\.date) == [day(1, 12), day(1, 19)])
        #expect(poll.hasTiedBestDays)
        // The list breaks the tie by the earliest start.
        #expect(poll.initialDay.date == day(1, 12))
    }

    @Test func withNoYesAnywhereNoDayIsBest() throws {
        let poll = try #require(make([entry(timed(day(1, 5), at: 19), yes: 0, maybe: 2, no: 3)]))
        #expect(poll.days.allSatisfy { !$0.isBest })
        #expect(poll.hasAnswers)
    }

    @Test func untilAnyoneAnswersTheCalendarSaysSo() throws {
        let poll = try #require(make([entry(timed(day(1, 5), at: 19), yes: 0), entry(allDay(day(1, 6)), yes: 0)]))
        #expect(!poll.hasAnswers)
        #expect(poll.days.allSatisfy { $0.level == .none })
    }

    // MARK: Which polls fit

    @Test func anOptionPastMidnightLeavesOnlyTheList() {
        #expect(make([entry(timed(day(1, 5), at: 19), yes: 4), entry(timed(day(1, 6), at: 23, hours: 2), yes: 3)]) == nil)
    }

    @Test func anOptionEndingAtMidnightStaysOnItsDay() throws {
        let poll = try #require(make([entry(timed(day(1, 5), at: 22, hours: 2), yes: 4)]))
        #expect(poll.days.map(\.date) == [day(1, 5)])
    }

    @Test func aPollWithNoOptionsHasNoCalendar() {
        #expect(make([]) == nil)
    }

    @Test func allDayOptionsKeepThePollsDateAndTimedOnesMoveToTheViewersZone() throws {
        var auckland = calendar
        auckland.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        // 7 PM Thursday in Chicago is 2 PM Friday in Auckland.
        let poll = try #require(make(
            [entry(timed(day(1, 14), at: 19), yes: 7), entry(allDay(day(1, 16)), yes: 4)], calendar: auckland))
        #expect(poll.days.map(\.date) == [day(1, 15), day(1, 16)])
    }

    @Test func aTimedOptionCanCrossMidnightForOneViewerOnly() {
        var auckland = calendar
        auckland.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        // 4–7 AM Thursday in Chicago is 11 PM Thursday to 2 AM Friday in Auckland.
        let early = [entry(timed(day(1, 14), at: 4, hours: 3), yes: 3)]
        #expect(make(early) != nil)
        #expect(make(early, calendar: auckland) == nil)
    }

    // MARK: Layout

    @Test func weeksRunFromTheFirstOptionsWeekToTheLastsWithTheSpanMarked() throws {
        let poll = try #require(make([entry(timed(day(1, 5), at: 19), yes: 4), entry(timed(day(1, 14), at: 19), yes: 7)]))
        #expect(poll.rows.map(\.id) == ["header 2027-01-01", "week 2027-01-03", "week 2027-01-10"])
        #expect(poll.firstWeekday == 1)
        guard case .week(_, let slots) = poll.rows[1] else { Issue.record("Expected a week"); return }
        #expect(slots.map(kind) == ["outside", "outside", "day", "none", "none", "none", "none"])
        guard case .week(_, let last) = poll.rows[2] else { Issue.record("Expected a week"); return }
        #expect(last.map(kind) == ["none", "none", "none", "none", "day", "outside", "outside"])
    }

    @Test func weeksStartOnTheViewersFirstWeekday() throws {
        var monday = calendar
        monday.firstWeekday = 2
        let poll = try #require(make([entry(timed(day(1, 5), at: 19), yes: 4)], calendar: monday))
        #expect(poll.rows.map(\.id) == ["header 2027-01-01", "week 2027-01-04"])
    }

    @Test func oneEmptyWeekStaysButTwoOrMoreFoldIntoOneLine() throws {
        let oneGap = try #require(make([entry(timed(day(1, 5), at: 19), yes: 4), entry(timed(day(1, 19), at: 19), yes: 4)]))
        #expect(oneGap.rows.map(\.id) == ["header 2027-01-01", "week 2027-01-03", "week 2027-01-10", "week 2027-01-17"])

        let longGap = try #require(make([entry(timed(day(1, 5), at: 19), yes: 4), entry(timed(day(2, 9), at: 19), yes: 4)]))
        #expect(longGap.rows.map(\.id) == ["header 2027-01-01", "week 2027-01-03", "gap 2027-01-10", "header 2027-02-01", "week 2027-02-07"])
        guard case .gap(_, let weeks) = longGap.rows[2] else { Issue.record("Expected a gap"); return }
        #expect(weeks == 4)
    }

    @Test func aWeekThatStartsAMonthGetsItsName() throws {
        let poll = try #require(make([entry(timed(day(1, 25), at: 19), yes: 4), entry(timed(day(2, 3), at: 19), yes: 4)]))
        #expect(poll.rows.map(\.id) == ["header 2027-01-01", "week 2027-01-24", "header 2027-02-01", "week 2027-01-31"])
    }

    @Test func aFirstWeekAcrossTwoMonthsNamesBoth() throws {
        // Tuesday, March 30 and Friday, April 2 share a week.
        let poll = try #require(make([entry(timed(day(3, 30), at: 19), yes: 4), entry(timed(day(4, 2), at: 19), yes: 4)]))
        guard case .header(let month, let nextMonth) = poll.rows[0] else { Issue.record("Expected a header"); return }
        #expect(month == day(3, 1))
        #expect(nextMonth == day(4, 1))
        #expect(poll.rows.map(\.id) == ["header 2027-03-01", "week 2027-03-28"])
    }

    // MARK: VoiceOver

    @Test func eachDayReadsItsDateRankBestTimeAndCount() throws {
        let poll = try #require(make([
            entry(timed(day(1, 14), at: 19), yes: 7, maybe: 1),
            entry(timed(day(1, 14), at: 20), yes: 5, maybe: 2, no: 1),
            entry(allDay(day(1, 16)), yes: 4),
        ]))
        let locale = Locale(identifier: "en_US")
        #expect(poll.accessibilityLabel(for: try #require(poll.day(on: day(1, 14))), calendar: calendar, locale: locale)
            == "Thursday, January 14. Best day. Best time 7–8:30\u{202F}PM: 7 of 9 yes, 1 maybe. 2 times this day.")
        #expect(poll.accessibilityLabel(for: try #require(poll.day(on: day(1, 16))), calendar: calendar, locale: locale)
            == "Saturday, January 16. All day: 4 of 9 yes.")
    }

    private func kind(_ slot: ResultsCalendar.Slot) -> String {
        switch slot {
        case .options: "day"
        case .noOptions: "none"
        case .outside: "outside"
        }
    }
}

@Suite("Heat map labels")
struct HeatMapLabelTests {
    private let locale = Locale(identifier: "en_US")
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }()

    private func option(hour: Int, minute: Int = 0, isAllDay: Bool = false) -> PollTimeOption {
        let start = calendar.date(from: DateComponents(year: 2027, month: 1, day: 14, hour: hour, minute: minute))!
        return PollTimeOption(pollId: UUID(), startTime: start, endTime: start.addingTimeInterval(5400), isAllDay: isAllDay)
    }

    @Test func aCellShowsTheHourOrJustTheMinutesOffIt() {
        #expect(TimeOptionLabel.compactStart(of: option(hour: 19), calendar: calendar, locale: locale) == "7\u{202F}PM")
        #expect(TimeOptionLabel.compactStart(of: option(hour: 18, minute: 30), calendar: calendar, locale: locale) == "6:30")
        #expect(TimeOptionLabel.compactStart(of: option(hour: 18, minute: 30), calendar: calendar, locale: Locale(identifier: "en_GB"))
            == "18:30")
        #expect(TimeOptionLabel.compactStart(of: option(hour: 0, isAllDay: true), calendar: calendar, locale: locale) == "All day")
    }

    @Test func calendarDaysKnowTheirWeekday() {
        #expect(CalendarDay(year: 2027, month: 1, day: 1)?.weekday == 6)
        #expect(CalendarDay(year: 2027, month: 1, day: 3)?.weekday == 1)
    }
}
