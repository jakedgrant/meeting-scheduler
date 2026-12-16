import EventKit
import Foundation
import Synchronization
import XCTest
@testable import Shared

/// Replies to calendar Edge Function calls with canned responses keyed by function name.
private final class CoverageURLProtocol: URLProtocol {
    static let replies = Mutex<[String: (status: Int, body: String)]>([:])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let function = request.url?.lastPathComponent ?? ""
        guard let reply = Self.replies.withLock({ $0[function] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// F16 calendar coverage; see docs/calendar-coverage.md.
@MainActor
final class CalendarCoverageTests: XCTestCase {
    private let chicago = TimeZone(identifier: "America/Chicago")!

    private func day(_ value: String) -> CalendarDay { CalendarDay(value)! }
    private func instant(_ value: String) -> Date { try! Date(value, strategy: .iso8601) }

    private func allDay(_ date: String, in zone: String) -> PollTimeOption {
        let interval = day(date).allDayInterval(in: TimeZone(identifier: zone)!)
        return PollTimeOption(id: UUID(), pollId: UUID(), startTime: interval.start, endTime: interval.end, isAllDay: true, createdAt: Date())
    }

    private func timed(_ date: String, _ start: (Int, Int), _ end: (Int, Int), in zone: TimeZone) -> PollTimeOption {
        PollTimeOption(id: UUID(), pollId: UUID(),
                       startTime: try! day(date).instant(hour: start.0, minute: start.1, in: zone),
                       endTime: try! day(date).instant(hour: end.0, minute: end.1, in: zone), isAllDay: false, createdAt: Date())
    }

    private func period(
        allDay: Bool = false, start: Date, end: Date, availability: EKEventAvailability = .busy,
        status: EKEventStatus = .confirmed, declined: Bool = false, calendarType: EKCalendarType = .calDAV
    ) -> DeviceBusyPeriod? {
        DeviceBusyPeriod.of(isAllDay: allDay, start: start, end: end, availability: availability, status: status,
                            declined: declined, calendarType: calendarType, in: chicago)
    }

    func testFreeCancelledDeclinedAndHolidayEventsAreNotBusy() {
        let start = instant("2026-11-02T15:00:00Z"), end = instant("2026-11-02T16:00:00Z")
        XCTAssertNil(period(start: start, end: end, availability: .free))
        XCTAssertNil(period(start: start, end: end, status: .canceled))
        XCTAssertNil(period(start: start, end: end, declined: true))
        XCTAssertEqual(period(start: start, end: end, availability: .tentative), .timed(start: start, end: end))
        // Timed events keep counting when the source reports no availability.
        XCTAssertEqual(period(start: start, end: end, availability: .notSupported), .timed(start: start, end: end))

        // EventKit all-day events run from local midnight to 23:59:59 on the last date.
        let dayStart = day("2026-11-02").start(in: chicago)
        let dayEnd = day("2026-11-03").start(in: chicago).addingTimeInterval(-1)
        XCTAssertEqual(period(allDay: true, start: dayStart, end: dayEnd), .allDay(first: day("2026-11-02"), end: day("2026-11-03")))
        XCTAssertEqual(period(allDay: true, start: dayStart, end: day("2026-11-03").start(in: chicago)),
                       .allDay(first: day("2026-11-02"), end: day("2026-11-03")))
        XCTAssertNil(period(allDay: true, start: dayStart, end: dayEnd, availability: .free))
        XCTAssertNil(period(allDay: true, start: dayStart, end: dayEnd, availability: .notSupported))
        XCTAssertNil(period(allDay: true, start: dayStart, end: dayEnd, calendarType: .birthday))
        XCTAssertNil(period(allDay: true, start: dayStart, end: dayEnd, calendarType: .subscription))
    }

    func testBusyAllDayEventsMatchAllDayOptionsByDateInEveryPollZone() {
        let event = DeviceBusyPeriod.allDay(first: day("2026-11-02"), end: day("2026-11-03"))
        for zone in ["Pacific/Auckland", "America/Chicago", "America/Santiago", "UTC"] {
            let before = allDay("2026-11-01", in: zone), same = allDay("2026-11-02", in: zone), after = allDay("2026-11-03", in: zone)
            XCTAssertEqual(DeviceBusyPeriod.busyOptionIds([before, same, after], pollTimeZone: zone, periods: [event], deviceZone: chicago,
                                                           window: .none),
                           [same.id], zone)
        }
    }

    func testAllDayEventsCoverTheirDatesInTheDeviceZoneForTimedOptions() {
        // A two-date event (Nov 2 and 3) after the Chicago fall-back day, Nov 1.
        let event = DeviceBusyPeriod.allDay(first: day("2026-11-02"), end: day("2026-11-04"))
        let lateBefore = timed("2026-11-01", (23, 0), (23, 59), in: chicago)
        let firstMorning = timed("2026-11-02", (0, 0), (1, 0), in: chicago)
        let lastNight = timed("2026-11-03", (23, 0), (23, 59), in: chicago)
        let after = timed("2026-11-04", (0, 0), (1, 0), in: chicago)
        // 08:00 Nov 3 in Auckland is mid-afternoon Nov 2 in Chicago.
        let otherZone = timed("2026-11-03", (8, 0), (9, 0), in: TimeZone(identifier: "Pacific/Auckland")!)
        XCTAssertEqual(
            DeviceBusyPeriod.busyOptionIds([lateBefore, firstMorning, lastNight, after, otherZone], pollTimeZone: "UTC",
                                           periods: [event], deviceZone: chicago, window: .none),
            [firstMorning.id, lastNight.id, otherZone.id])
    }

    func testTimedEventsOverlapStoredOptionIntervalsWithExclusiveEnds() {
        let meeting = DeviceBusyPeriod.timed(start: instant("2026-11-02T15:00:00Z"), end: instant("2026-11-02T16:00:00Z"))
        let touchingBefore = timed("2026-11-02", (8, 0), (9, 0), in: chicago)
        let overlapping = timed("2026-11-02", (9, 30), (10, 30), in: chicago)
        let touchingAfter = timed("2026-11-02", (10, 0), (11, 0), in: chicago)
        let sameDate = allDay("2026-11-02", in: "America/Chicago")
        let otherDate = allDay("2026-11-03", in: "America/Chicago")
        XCTAssertEqual(
            DeviceBusyPeriod.busyOptionIds([touchingBefore, overlapping, touchingAfter, sameDate, otherDate],
                                           pollTimeZone: "America/Chicago", periods: [meeting], deviceZone: chicago,
                                           window: .none),
            [overlapping.id, sameDate.id])
    }

    func testTheConflictWindowChoicesAreFifteenMinuteStepsUpToThreeHours() {
        // These must match the profiles column check and the other clients.
        XCTAssertEqual(ConflictWindow.allCases.map(\.minutes), Array(stride(from: 0, through: 180, by: 15)))
        XCTAssertEqual(ConflictWindow.fortyFiveMinutes.label, "45 minutes")
        XCTAssertEqual(ConflictWindow.oneHourFifteenMinutes.label, "1 hour, 15 minutes")
        XCTAssertEqual(ConflictWindow.threeHours.label, "3 hours")
    }

    func testTheConflictWindowWidensTimedOptionsOnly() {
        // 09:00-10:00 in Chicago.
        let meeting = DeviceBusyPeriod.timed(start: instant("2026-11-02T15:00:00Z"), end: instant("2026-11-02T16:00:00Z"))
        let halfHourAfter = timed("2026-11-02", (10, 30), (11, 30), in: chicago)
        let hourBefore = timed("2026-11-02", (7, 0), (8, 0), in: chicago)
        let nextDate = allDay("2026-11-03", in: "America/Chicago")
        let busy = { [chicago] (window: ConflictWindow) in
            DeviceBusyPeriod.busyOptionIds([halfHourAfter, hourBefore, nextDate], pollTimeZone: "America/Chicago",
                                           periods: [meeting], deviceZone: chicago, window: window)
        }
        XCTAssertEqual(busy(.none), [])
        // Widened intervals stay half-open, so a gap of exactly the window is not a conflict.
        XCTAssertEqual(busy(.thirtyMinutes), [])
        XCTAssertEqual(busy(.oneHour), [halfHourAfter.id])
        XCTAssertEqual(busy(.oneHourFifteenMinutes), [halfHourAfter.id, hourBefore.id])

        // An all-day event on Nov 3 is near a timed option that ends at 23:30 on Nov 2, but never
        // near the all-day option on Nov 2.
        let holiday = DeviceBusyPeriod.allDay(first: day("2026-11-03"), end: day("2026-11-04"))
        let lateEvening = timed("2026-11-02", (22, 30), (23, 30), in: chicago)
        let sameDate = allDay("2026-11-02", in: "America/Chicago")
        XCTAssertEqual(
            DeviceBusyPeriod.busyOptionIds([lateEvening, sameDate], pollTimeZone: "America/Chicago", periods: [holiday],
                                           deviceZone: chicago, window: .oneHour),
            [lateEvening.id])
    }

    func testTheGoogleRequestSendsTheWindowOnlyWhenSetAndMarksAllDayOptions() throws {
        let timedOption = timed("2026-11-02", (9, 0), (10, 0), in: chicago)
        let dayOption = allDay("2026-11-03", in: "America/Chicago")
        func body(_ window: ConflictWindow) throws -> NSDictionary {
            let data = try JSONEncoder().encode(GoogleCalendarConflictRequest([timedOption, dayOption], window: window))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        }
        let options: [NSDictionary] = [
            ["id": timedOption.id.uuidString, "start_time": "2026-11-02T15:00:00Z", "end_time": "2026-11-02T16:00:00Z"],
            ["id": dayOption.id.uuidString, "start_time": "2026-11-03T06:00:00Z", "end_time": "2026-11-04T06:00:00Z",
             "all_day": true],
        ]
        // No window sends no field, so a backend that predates it still answers.
        XCTAssertEqual(try body(.none), ["timeOptions": options])
        XCTAssertEqual(try body(.oneHour), ["timeOptions": options, "conflictWindowMinutes": 60])
    }

    func testAFailedSourceLeavesEveryNonBusyOptionUnchecked() {
        let a = UUID(), b = UUID(), c = UUID()
        let checked = CalendarCheckResult(optionIds: [a, b, c], sources: [(.appleCalendar, [a]), (.googleCalendar, [UUID()])])
        XCTAssertEqual(checked.busyIds, [a])
        XCTAssertEqual(checked.uncheckedIds, [])
        XCTAssertEqual(checked.checkedSources, [.appleCalendar, .googleCalendar])

        let partial = CalendarCheckResult(optionIds: [a, b, c], sources: [(.appleCalendar, [a]), (.googleCalendar, nil)])
        XCTAssertEqual(partial.busyIds, [a])
        XCTAssertEqual(partial.uncheckedIds, [b, c])
        XCTAssertEqual(partial.checkedSources, [.appleCalendar])
        XCTAssertEqual(partial.failedSources, [.googleCalendar])
        XCTAssertEqual(CalendarCheckResult(optionIds: [a], sources: []), .none)
    }

    func testBusyOptionsRecordWhichSourcesReportThem() {
        let a = UUID(), b = UUID(), c = UUID()
        let result = CalendarCheckResult(
            optionIds: [a, b, c], sources: [(.appleCalendar, [a, b]), (.googleCalendar, [b, UUID()])])
        XCTAssertEqual(result.busySources[a], [.appleCalendar])
        XCTAssertEqual(result.busySources[b], [.appleCalendar, .googleCalendar])
        XCTAssertNil(result.busySources[c])
    }

    func testGoogleFailuresAndUnrecognizedCoverageAreUncheckedNotConflictFree() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CoverageURLProtocol.self]
        let api = SupabaseService.apiClient(url: URL(string: "https://calendar-coverage.invalid")!, key: "test-only",
                                            transport: URLSession(configuration: configuration))
        let suite = "calendar-coverage-\(UUID())"
        let preferences = UserDefaults(suiteName: suite)!
        defer {
            preferences.removePersistentDomain(forName: suite)
            CoverageURLProtocol.replies.withLock { $0 = [:] }
        }
        let account = UUID()
        let service = CalendarService(preferences: preferences, client: api,
                                      requestCredentials: { AccountRequestCredentials(accountId: account, generation: 1, accessToken: "token") })
        service.accountDidChange(to: account)
        CoverageURLProtocol.replies.withLock {
            $0["calendar-connection"] = (200, #"{"connected":true,"accountEmail":"a@example.test","requiresReconnect":false,"revocationPending":false}"#)
        }
        await service.refreshGoogleCalendarConnection()
        XCTAssertTrue(service.googleCalendarEnabled)

        let busy = timed("2026-11-02", (9, 0), (10, 0), in: chicago), free = timed("2026-11-02", (11, 0), (12, 0), in: chicago)
        let cases: [(name: String, status: Int, body: String, checked: Bool)] = [
            ("primary", 200, #"{"success":true,"coverage":"primary","conflictingIds":["\#(busy.id.uuidString)"]}"#, true),
            ("provider error", 503, #"{"error":"provider_unavailable"}"#, false),
            ("rate limited", 429, #"{"success":false,"error":"rate_limited","retryAfter":17}"#, false),
            ("unrecognized coverage", 200, #"{"success":true,"coverage":"all","conflictingIds":[]}"#, false),
            ("missing coverage", 200, #"{"success":true,"conflictingIds":[]}"#, false),
        ]
        for testCase in cases {
            CoverageURLProtocol.replies.withLock { $0["check-calendar-conflicts"] = (testCase.status, testCase.body) }
            let result = await service.checkConflicts(for: [busy, free], pollTimeZone: "America/Chicago", window: .none)
            XCTAssertEqual(result.busyIds, testCase.checked ? [busy.id] : [], testCase.name)
            XCTAssertEqual(result.uncheckedIds, testCase.checked ? [] : [busy.id, free.id], testCase.name)
            XCTAssertEqual(result.checkedSources, testCase.checked ? [.googleCalendar] : [], testCase.name)
            XCTAssertEqual(result.failedSources, testCase.checked ? [] : [.googleCalendar], testCase.name)
            XCTAssertFalse(service.googleCalendarLoading, testCase.name)
        }
    }
}
