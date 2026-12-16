import XCTest
@testable import Shared

/// Tests both InMemoryPersistenceProvider and SwiftDataPersistenceProvider against
/// the same PersistenceProviderProtocol contract.
@MainActor
final class PersistenceProviderTests: XCTestCase {

    // MARK: - Helpers

    private func makeProviders() -> [any PersistenceProviderProtocol] {
        [
            InMemoryPersistenceProvider(),
            SwiftDataPersistenceProvider(inMemory: true),
        ]
    }

    private func makeSamplePoll(
        id: UUID = UUID(),
        creatorId: UUID = UUID(),
        title: String = "Test Poll",
        updatedAt: Date = Date()
    ) -> Poll {
        Poll(
            id: id,
            creatorId: creatorId,
            title: title,
            status: .active,
            updatedAt: updatedAt,
            shareCode: "ABC123"
        )
    }

    private func makeSampleProfile(id: UUID = UUID()) -> Profile {
        Profile(id: id, email: "test@example.com", displayName: "Test User")
    }

    // MARK: - Poll CRUD

    func testSaveAndFetchPolls() throws {
        for provider in makeProviders() {
            let poll = makeSamplePoll()
            try provider.savePolls([poll])
            let fetched = try provider.fetchAllPolls()
            XCTAssertEqual(fetched.count, 1)
            XCTAssertEqual(fetched.first?.id, poll.id)
            XCTAssertEqual(fetched.first?.title, "Test Poll")
        }
    }

    func testFetchPollById() throws {
        for provider in makeProviders() {
            let poll = makeSamplePoll()
            try provider.savePolls([poll])
            let fetched = try provider.fetchPoll(id: poll.id)
            XCTAssertNotNil(fetched)
            XCTAssertEqual(fetched?.id, poll.id)
        }
    }

    func testFetchPollByIdReturnsNilForMissing() throws {
        for provider in makeProviders() {
            let fetched = try provider.fetchPoll(id: UUID())
            XCTAssertNil(fetched)
        }
    }

    func testDeletePoll() throws {
        for provider in makeProviders() {
            let poll = makeSamplePoll()
            try provider.savePolls([poll])
            try provider.deletePoll(id: poll.id)
            let fetched = try provider.fetchPoll(id: poll.id)
            XCTAssertNil(fetched)
        }
    }

    // MARK: - Conflict Resolution (updatedAt)

    func testSavePollServerWinsWhenNewer() throws {
        for provider in makeProviders() {
            let id = UUID()
            let older = makeSamplePoll(id: id, title: "Old Title", updatedAt: Date(timeIntervalSince1970: 1000))
            let newer = makeSamplePoll(id: id, title: "New Title", updatedAt: Date(timeIntervalSince1970: 2000))

            try provider.savePolls([older])
            try provider.savePolls([newer])

            let fetched = try provider.fetchPoll(id: id)
            XCTAssertEqual(fetched?.title, "New Title")
        }
    }

    func testSavePollLocalPreservedWhenServerOlder() throws {
        for provider in makeProviders() {
            let id = UUID()
            let newer = makeSamplePoll(id: id, title: "Newer Title", updatedAt: Date(timeIntervalSince1970: 2000))
            let older = makeSamplePoll(id: id, title: "Older Title", updatedAt: Date(timeIntervalSince1970: 1000))

            try provider.savePolls([newer])
            try provider.savePolls([older])

            let fetched = try provider.fetchPoll(id: id)
            XCTAssertEqual(fetched?.title, "Newer Title")
        }
    }

    // MARK: - Poll Detail (composite)

    func testDiskDetailSurvivesProviderRecreation() throws {
        let account = UUID()
        let poll = Poll(creatorId: account, title: "Persisted visit")
        let option = PollTimeOption(pollId: poll.id, startTime: Date(timeIntervalSince1970: 100),
                                    endTime: Date(timeIntervalSince1970: 200))
        do {
            let first = SwiftDataPersistenceProvider()
            try first.selectAccount(account)
            try first.savePollDetail(PollDetail(poll: poll, timeOptions: [option], participants: [], responses: []))
        }
        let restored = SwiftDataPersistenceProvider()
        try restored.selectAccount(account)
        defer { try? restored.clearAll() }
        XCTAssertEqual(try restored.fetchPollDetail(id: poll.id)?.poll.title, "Persisted visit")
        XCTAssertEqual(try restored.fetchPollDetail(id: poll.id)?.timeOptions.map(\.id), [option.id])
    }

    func testSaveAndFetchPollDetail() throws {
        for provider in makeProviders() {
            let pollId = UUID()
            let poll = makeSamplePoll(id: pollId)
            let timeOption = PollTimeOption(pollId: pollId, startTime: Date(), endTime: Date().addingTimeInterval(3600))
            let participant = PollParticipant(pollId: pollId, userId: UUID())
            let response = AvailabilityResponse(participantId: participant.id, timeOptionId: timeOption.id, status: .available)

            let detail = PollDetail(poll: poll, timeOptions: [timeOption], participants: [participant], responses: [response])
            try provider.savePollDetail(detail)

            let fetched = try provider.fetchPollDetail(id: pollId)
            XCTAssertNotNil(fetched)
            XCTAssertEqual(fetched?.poll.id, pollId)
            XCTAssertEqual(fetched?.timeOptions.count, 1)
            XCTAssertEqual(fetched?.participants.count, 1)
            XCTAssertEqual(fetched?.responses.count, 1)
        }
    }

    // MARK: - Poll Metadata

    func testSaveAndFetchParticipantCounts() throws {
        for provider in makeProviders() {
            let pollId = UUID()
            try provider.savePollParticipantCount(5, for: pollId)
            let counts = try provider.fetchPollParticipantCounts()
            XCTAssertEqual(counts[pollId], 5)
        }
    }

    func testSaveAndFetchTimeRanges() throws {
        for provider in makeProviders() {
            let pollId = UUID()
            let earliest = Date(timeIntervalSince1970: 1000)
            let latest = Date(timeIntervalSince1970: 2000)
            try provider.savePollTimeRange(earliest: earliest, latest: latest, for: pollId)
            let ranges = try provider.fetchPollTimeRanges()
            XCTAssertEqual(ranges[pollId]?.earliest, earliest)
            XCTAssertEqual(ranges[pollId]?.latest, latest)
        }
    }

    // MARK: - Time Options

    func testSaveAndFetchTimeOptions() throws {
        for provider in makeProviders() {
            let pollId = UUID()
            let poll = makeSamplePoll(id: pollId)
            try provider.savePolls([poll])

            let option = PollTimeOption(pollId: pollId, startTime: Date(), endTime: Date().addingTimeInterval(3600))
            try provider.saveTimeOptions([option], for: pollId)

            let fetched = try provider.fetchTimeOptions(for: pollId)
            XCTAssertEqual(fetched.count, 1)
            XCTAssertEqual(fetched.first?.id, option.id)
        }
    }

    // MARK: - Participants

    func testSaveAndFetchParticipants() throws {
        for provider in makeProviders() {
            let pollId = UUID()
            let poll = makeSamplePoll(id: pollId)
            try provider.savePolls([poll])

            let participant = PollParticipant(
                pollId: pollId,
                userId: UUID(),
                profiles: PollParticipant.ParticipantProfile(displayName: "Jane")
            )
            try provider.saveParticipants([participant], for: pollId)

            let fetched = try provider.fetchParticipants(for: pollId)
            XCTAssertEqual(fetched.count, 1)
            XCTAssertEqual(fetched.first?.displayName, "Jane")
        }
    }

    func testParticipantSubmissionTimestampSurvivesCachingUpdatesAndClearing() throws {
        for provider in makeProviders() {
            let poll = makeSamplePoll()
            try provider.savePolls([poll])
            var participant = PollParticipant(pollId: poll.id, anonymousName: "Guest",
                updatedAt: Date(timeIntervalSince1970: 1_000))
            try provider.saveParticipants([participant], for: poll.id)
            XCTAssertNil(try provider.fetchParticipants(for: poll.id).first?.submittedAt)

            participant.submittedAt = Date(timeIntervalSince1970: 2_000)
            participant.updatedAt = Date(timeIntervalSince1970: 2_000)
            try provider.saveParticipants([participant], for: poll.id)
            XCTAssertEqual(try provider.fetchParticipants(for: poll.id).first?.submittedAt, participant.submittedAt)

            participant.submittedAt = nil
            participant.updatedAt = Date(timeIntervalSince1970: 3_000)
            try provider.saveParticipants([participant], for: poll.id)
            XCTAssertNil(try provider.fetchParticipants(for: poll.id).first?.submittedAt)
        }
    }

    func testParticipantDecodingAcceptsHistoricalPayloadsAndSubmissionTimestamp() throws {
        let legacy = Data("""
            {"id":"00000000-0000-4000-8000-000000000001",
             "poll_id":"00000000-0000-4000-8000-000000000002",
             "anonymous_name":"Guest",
             "access_token":"00000000-0000-4000-8000-000000000001",
             "created_at":"2026-11-23T10:00:00Z","updated_at":"2026-11-23T10:00:00Z"}
            """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertNil(try decoder.decode(PollParticipant.self, from: legacy).submittedAt)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        json["submitted_at"] = "2026-11-23T12:34:56Z"
        let data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try decoder.decode(PollParticipant.self, from: data).submittedAt,
                       ISO8601DateFormatter().date(from: "2026-11-23T12:34:56Z"))
        json["submitted_at"] = NSNull()
        let pending = try JSONSerialization.data(withJSONObject: json)
        XCTAssertNil(try decoder.decode(PollParticipant.self, from: pending).submittedAt)
    }

    // MARK: - Availability Responses

    func testSaveAndFetchResponses() throws {
        for provider in makeProviders() {
            let participantId = UUID()
            let response = AvailabilityResponse(
                participantId: participantId,
                timeOptionId: UUID(),
                status: .available
            )
            try provider.saveResponses([response])

            let fetched = try provider.fetchResponses(for: [participantId])
            XCTAssertEqual(fetched.count, 1)
            XCTAssertEqual(fetched.first?.status, .available)
        }
    }

    func testFetchResponsesReturnsEmptyForNoIds() throws {
        for provider in makeProviders() {
            let fetched = try provider.fetchResponses(for: [])
            XCTAssertTrue(fetched.isEmpty)
        }
    }

    // MARK: - Profile

    func testSaveAndFetchProfile() throws {
        for provider in makeProviders() {
            let profile = makeSampleProfile()
            try provider.saveProfile(profile)

            let fetched = try provider.fetchProfile(id: profile.id)
            XCTAssertNotNil(fetched)
            XCTAssertEqual(fetched?.email, "test@example.com")
            XCTAssertEqual(fetched?.displayName, "Test User")
        }
    }

    func testTheCachedProfileKeepsTheConflictWindow() throws {
        for provider in makeProviders() {
            var profile = makeSampleProfile()
            profile.conflictWindow = .oneHour
            try provider.saveProfile(profile)
            XCTAssertEqual(try provider.fetchProfile(id: profile.id)?.conflictWindow, .oneHour)
        }
    }

    func testProfileDecodingFallsBackToNoConflictWindow() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func decode(_ window: String?) throws -> ConflictWindow {
            let field = window.map { #","conflict_window_minutes":\#($0)"# } ?? ""
            let json = #"{"id":"00000000-0000-4000-8000-000000000001","email":"a@example.test","timezone":"UTC","created_at":"2026-11-23T10:00:00Z","updated_at":"2026-11-23T10:00:00Z"\#(field)}"#
            return try decoder.decode(Profile.self, from: Data(json.utf8)).conflictWindow
        }
        // A server that predates the column, or a choice this build doesn't offer, checks overlaps only.
        XCTAssertEqual(try decode(nil), ConflictWindow.none)
        XCTAssertEqual(try decode("50"), ConflictWindow.none)
        XCTAssertEqual(try decode("null"), ConflictWindow.none)
        XCTAssertEqual(try decode("60"), .oneHour)
        XCTAssertEqual(try decode("75"), .oneHourFifteenMinutes)
        XCTAssertEqual(try decode("180"), .threeHours)
    }

    func testProfileConflictResolution() throws {
        for provider in makeProviders() {
            let id = UUID()
            let older = Profile(id: id, email: "old@test.com", displayName: "Old", updatedAt: Date(timeIntervalSince1970: 1000))
            let newer = Profile(id: id, email: "new@test.com", displayName: "New", updatedAt: Date(timeIntervalSince1970: 2000))

            try provider.saveProfile(older)
            try provider.saveProfile(newer)

            let fetched = try provider.fetchProfile(id: id)
            XCTAssertEqual(fetched?.displayName, "New")
        }
    }

    // MARK: - Cache Management

    func testIsFreshReturnsFalseForUnknownId() {
        for provider in makeProviders() {
            XCTAssertFalse(provider.isFresh(UUID(), maxAge: 300))
        }
    }

    /// Sync stamps and the freshness cutoff both come from the injected clock, so the
    /// wall clock can't make a just-saved poll stale or keep an old one fresh.
    func testFreshnessReadsTheInjectedClock() throws {
        var now = Date(timeIntervalSince1970: 1_000)
        let providers: [any PersistenceProviderProtocol] = [
            InMemoryPersistenceProvider(now: { now }),
            SwiftDataPersistenceProvider(inMemory: true, now: { now }),
        ]
        for provider in providers {
            now = Date(timeIntervalSince1970: 1_000)
            let poll = makeSamplePoll(updatedAt: Date(timeIntervalSince1970: 0))
            let profile = makeSampleProfile()
            try provider.savePolls([poll])
            try provider.saveProfile(profile)
            XCTAssertTrue(provider.isFresh(poll.id, maxAge: 300))
            XCTAssertTrue(provider.isFresh(profile.id, maxAge: 300))
            now = now.addingTimeInterval(301)
            XCTAssertFalse(provider.isFresh(poll.id, maxAge: 300))
            XCTAssertFalse(provider.isFresh(profile.id, maxAge: 300))
            // A newer copy renews the stamp at the injected time.
            try provider.savePolls([makeSamplePoll(id: poll.id, updatedAt: Date(timeIntervalSince1970: 1))])
            XCTAssertTrue(provider.isFresh(poll.id, maxAge: 300))
        }
    }

    func testClearAll() throws {
        for provider in makeProviders() {
            let poll = makeSamplePoll()
            let profile = makeSampleProfile()
            try provider.savePolls([poll])
            try provider.saveProfile(profile)
            try provider.savePollParticipantCount(3, for: poll.id)

            try provider.clearAll()

            XCTAssertTrue(try provider.fetchAllPolls().isEmpty)
            XCTAssertNil(try provider.fetchProfile(id: profile.id))
            XCTAssertTrue(try provider.fetchPollParticipantCounts().isEmpty)
        }
    }
    func testAccountTransitionRemovesCachedPollsAndMetadata() throws {
        for provider in makeProviders() {
            try provider.selectAccount(UUID())
            let poll = makeSamplePoll()
            try provider.savePollDetail(PollDetail(poll: poll, timeOptions: [], participants: [], responses: []))
            try provider.savePollParticipantCount(9, for: poll.id)
            try provider.selectAccount(nil)
            try provider.selectAccount(UUID())
            XCTAssertTrue(try provider.fetchAllPolls().isEmpty)
            XCTAssertNil(try provider.fetchPollDetail(id: poll.id))
            XCTAssertTrue(try provider.fetchPollParticipantCounts().isEmpty)
        }
    }

    func testListUpsertCannotRenewDetailFreshness() throws {
        var now = Date(timeIntervalSince1970: 1_000)
        let providers: [any PersistenceProviderProtocol] = [
            InMemoryPersistenceProvider(now: { now }),
            SwiftDataPersistenceProvider(inMemory: true, now: { now }),
        ]
        for provider in providers {
            now = Date(timeIntervalSince1970: 1_000)
            let poll = makeSamplePoll()
            try provider.savePolls([poll])
            XCTAssertFalse(provider.isDetailFresh(poll.id, maxAge: 300))
            try provider.savePollDetail(PollDetail(poll: poll, timeOptions: [], participants: [], responses: []))
            XCTAssertTrue(provider.isDetailFresh(poll.id, maxAge: 300))
            now = now.addingTimeInterval(301)
            try provider.savePolls([poll])
            XCTAssertFalse(provider.isDetailFresh(poll.id, maxAge: 300))
            try provider.invalidatePollDetail(poll.id)
            try provider.savePolls([poll])
            XCTAssertFalse(provider.isDetailFresh(poll.id, maxAge: 300))
            XCTAssertNil(try provider.fetchPollDetail(id: poll.id))
        }
    }

    func testCompleteSnapshotReconcilesDeletedChildrenAndResponses() throws {
        for provider in makeProviders() {
            let poll = makeSamplePoll()
            let option = PollTimeOption(pollId: poll.id, startTime: Date(), endTime: Date().addingTimeInterval(60))
            let participant = PollParticipant(pollId: poll.id, userId: UUID())
            let response = AvailabilityResponse(participantId: participant.id, timeOptionId: option.id, status: .available)
            try provider.savePollDetail(PollDetail(poll: poll, timeOptions: [option], participants: [participant], responses: [response]))
            // Participant and option survive, but the response is absent in the authoritative read.
            try provider.savePollDetail(PollDetail(poll: poll, timeOptions: [option], participants: [participant], responses: []))
            XCTAssertTrue(try provider.fetchPollDetail(id: poll.id)?.responses.isEmpty == true)
            try provider.savePollDetail(PollDetail(poll: poll, timeOptions: [], participants: [], responses: []))
            let offline = try provider.fetchPollDetail(id: poll.id)
            XCTAssertTrue(offline?.participants.isEmpty == true)
            XCTAssertTrue(offline?.timeOptions.isEmpty == true)
            XCTAssertTrue(try provider.fetchResponses(for: [participant.id]).isEmpty)
        }
    }

    func testCompletePollListEvictsDeletedPollButPartialReadDoesNot() throws {
        for provider in makeProviders() {
            let first = makeSamplePoll()
            let second = makeSamplePoll()
            try provider.savePollDetail(PollDetail(poll: first, timeOptions: [], participants: [], responses: []))
            try provider.savePolls([second])
            XCTAssertEqual(try provider.fetchAllPolls().count, 2)
            try provider.replacePollsSnapshot([second])
            XCTAssertNil(try provider.fetchPoll(id: first.id))
            XCTAssertNil(try provider.fetchPollDetail(id: first.id))
            XCTAssertEqual(try provider.fetchAllPolls().map(\.id), [second.id])
        }
    }

    func testScopedResponseSnapshotDeletesMissingRowsIncludingEmptyResults() throws {
        for provider in makeProviders() {
            let first = UUID()
            let second = UUID()
            let responseA = AvailabilityResponse(participantId: first, timeOptionId: UUID(), status: .available)
            let responseB = AvailabilityResponse(participantId: second, timeOptionId: UUID(), status: .maybe)
            try provider.saveResponses([responseA, responseB])
            try provider.replaceResponsesSnapshot([], for: [first])
            XCTAssertTrue(try provider.fetchResponses(for: [first]).isEmpty)
            XCTAssertEqual(try provider.fetchResponses(for: [second]).map(\.id), [responseB.id])
        }
    }

    func testOnlyAuthoritativeMembershipAppearsInCachedList() throws {
        for provider in makeProviders() {
            let invitation = makeSamplePoll()
            let membership = makeSamplePoll()
            try provider.savePollDetail(PollDetail(poll: invitation, timeOptions: [], participants: [], responses: []))
            try provider.saveListedPolls([membership])
            XCTAssertEqual(try provider.fetchListedPolls().map(\.id), [membership.id])
            try provider.replacePollsSnapshot([])
            XCTAssertTrue(try provider.fetchListedPolls().isEmpty)
        }
    }

}
