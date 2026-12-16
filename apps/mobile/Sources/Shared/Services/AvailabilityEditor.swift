import Foundation

/// The detail screen edits a draft; only command results become saved state.
@MainActor
@Observable
public final class AvailabilityEditor {
    public var responses: [UUID: AvailabilityStatus] = [:] { didSet { retainDraft() } }
    public var comment = "" { didSet { retainDraft() } }
    /// The order of the cards still to answer, kept so leaving mid-stack comes back to it.
    public var stackOrder: [UUID]? { didSet { retainDraft() } }
    public private(set) var saved: AvailabilitySnapshot?
    public private(set) var isSaving = false
    public private(set) var isLoading = false
    public private(set) var needsConflictReview = false
    public private(set) var isClosed = false
    public private(set) var errorMessage: String?
    public private(set) var didSave = false
    private var notes: [UUID: String] = [:]
    private var generation: UInt64 = 0
    private var loadGeneration: UInt64 = 0
    private var pending: SaveAvailabilityRequest?

    /// The draft kept on the device for one account and poll, so it survives the screen closing
    /// and the app quitting.
    struct Recovery: Codable {
        var responses: [UUID: AvailabilityStatus]
        var comment: String
        var notes: [UUID: String]
        var saved: AvailabilitySnapshot?
        var pending: SaveAvailabilityRequest?
        var needsConflictReview: Bool
        var stackOrder: [UUID]?
    }

    /// Where drafts are kept. Tests point this at their own suite.
    public static var recoveryDefaults: UserDefaults = .standard
    private var accountId: UUID?
    private var pollId: UUID?
    private var restoring = false
    private var recoveredDraft = false

    public init() {}

    /// Restores the account's draft for the poll, kept on the device across screens, logout and
    /// relaunch. Creation's separate durable envelope remains unchanged.
    public func selectAccount(_ accountId: UUID?, pollId: UUID) {
        retainDraft()
        restoring = true
        self.accountId = nil; self.pollId = nil
        reset()
        self.accountId = accountId; self.pollId = pollId
        restoreRecovery()
        restoring = false
    }

    private func restoreRecovery() {
        guard let accountId, let pollId, let value = Self.recovery(accountId: accountId, pollId: pollId) else { return }
        responses = value.responses; comment = value.comment; notes = value.notes
        saved = value.saved; pending = value.pending; needsConflictReview = value.needsConflictReview
        stackOrder = value.stackOrder
        recoveredDraft = true
    }

    /// Retain retry identity, then fence suspended work when its screen leaves.
    public func suspend() {
        retainDraft()
        restoring = true
        accountId = nil; pollId = nil
        reset()
        restoring = false
    }

    private func retainDraft() {
        guard !restoring, let accountId, let pollId else { return }
        Self.store(
            Recovery(
                responses: responses, comment: comment, notes: notes, saved: saved, pending: pending,
                needsConflictReview: needsConflictReview, stackOrder: stackOrder),
            accountId: accountId, pollId: pollId)
    }

    /// Forgets the stored draft of a membership that was left, even after its screen closed.
    public static func forgetRecovery(accountId: UUID, pollId: UUID) {
        recoveryDefaults.removeObject(forKey: recoveryKey(accountId: accountId, pollId: pollId))
    }

    /// After leaving the poll: its answers are gone, so its draft and retry identity go too.
    public func discard() {
        restoring = true
        if let accountId, let pollId { Self.forgetRecovery(accountId: accountId, pollId: pollId) }
        reset()
        restoring = false
    }

    public func reset() {
        recoveredDraft = false
        generation &+= 1
        loadGeneration &+= 1
        responses = [:]; comment = ""; notes = [:]; saved = nil; pending = nil; stackOrder = nil
        isSaving = false; isLoading = false; needsConflictReview = false
        isClosed = false; errorMessage = nil; didSave = false
    }

    private var answers: [AvailabilityAnswer] {
        responses.keys.sorted { $0.uuidString < $1.uuidString }.map {
            AvailabilityAnswer(timeOptionId: $0, status: responses[$0]!, note: notes[$0])
        }
    }
    private var trimmedComment: String? {
        let value = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    public var isSaved: Bool {
        guard let saved else { return false }
        return pending == nil && matches(saved)
    }

    /// The saved answers by option, for comparing the draft against.
    public var savedResponses: [UUID: AvailabilityStatus] { saved?.statusesByOption ?? [:] }

    private func matches(_ snapshot: AvailabilitySnapshot) -> Bool {
        answers == snapshot.answers && trimmedComment == snapshot.comment
    }

    public func load(pollId: UUID, participantId: UUID, guestToken: String? = nil,
                     preservingDraft: Bool = false, using service: any PollServiceProtocol) async {
        // Recovery is kept per account and poll. A draft from a membership that was left
        // holds removed answers and can never be saved, so a rejoined membership starts clean.
        if let earlier = saved?.participantId ?? pending?.participantId, earlier != participantId { reset() }
        // An ambiguous command must retry its original version and UUID. A read
        // here would discard that envelope after a lost successful reply.
        // So it is resent, which an idempotent request makes safe, rather than replaced by a read.
        // A leave save of this same request may still be running from the last visit. Sending it
        // again at the same moment could fail one of the two, so wait for it and read what it left.
        if recoveredDraft, let requestId = pending?.requestId, let running = Self.leaveSavesInFlight[requestId] {
            let identity = generation
            _ = try? await running.value
            guard generation == identity else { return }
            restoring = true
            restoreRecovery()
            restoring = false
        }
        if recoveredDraft, pending != nil {
            recoveredDraft = false
            await save(pollId: pollId, participantId: participantId, guestToken: guestToken, using: service)
            return
        }
        let identity = generation
        // A kept draft that matches its own base holds no changes, so newer saved answers win.
        let recoveredChanges = recoveredDraft && saved.map { !matches($0) } == true
        let retainKnownDraft = (preservingDraft || recoveredChanges) && saved != nil
        // A kept draft built on an older version may now disagree with answers saved elsewhere.
        let staleBase = recoveredDraft ? saved.flatMap { matches($0) ? nil : $0.version } : nil
        recoveredDraft = false
        loadGeneration &+= 1
        let request = loadGeneration
        isLoading = true
        defer { if generation == identity && request == loadGeneration { isLoading = false } }
        do {
            let snapshot = try await service.getAvailability(pollId: pollId, participantId: participantId, guestToken: guestToken)
            guard generation == identity, request == loadGeneration, !Task.isCancelled else { return }
            guard snapshot.pollId == pollId, snapshot.participantId == participantId else { throw AvailabilityCommandError.invalidRequest }
            saved = snapshot
            pending = nil
            needsConflictReview = false
            errorMessage = nil
            if !retainKnownDraft { adoptDraft(snapshot) }
            if let staleBase, staleBase != snapshot.version, !matches(snapshot) {
                needsConflictReview = true
                errorMessage = AvailabilityCommandError.conflict.localizedDescription
            }
            retainDraft()
        } catch {
            guard generation == identity, request == loadGeneration, !Task.isCancelled else { return }
            errorMessage = "Saved responses could not be loaded. Your draft has been retained. Retry loading before saving."
        }
    }

    /// The command that saves the current draft, reusing a pending one with the same content so a
    /// retry keeps its identity. Nil until saved answers have loaded.
    public func saveRequest(pollId: UUID, participantId: UUID, guestToken: String? = nil) -> SaveAvailabilityRequest? {
        guard let saved else { return nil }
        let draft = answers
        let draftComment = trimmedComment
        if pending?.responses != draft || pending?.comment != draftComment {
            pending = SaveAvailabilityRequest(pollId: pollId, responses: draft, comment: draftComment,
                                              expectedVersion: saved.version, participantId: participantId, guestToken: guestToken)
        }
        retainDraft()
        return pending
    }

    public func save(pollId: UUID, participantId: UUID, guestToken: String? = nil, using service: any PollServiceProtocol) async {
        guard !isSaving, !isLoading, !needsConflictReview, !isClosed else { return }
        guard saved != nil else {
            errorMessage = "Load saved responses before saving. Your draft has been retained."
            return
        }
        guard comment.count <= 500 else { errorMessage = "Comment must be 500 characters or fewer."; return }
        guard let operation = saveRequest(pollId: pollId, participantId: participantId, guestToken: guestToken) else { return }
        let identity = generation
        isSaving = true; didSave = false; errorMessage = nil
        defer { if generation == identity { isSaving = false } }
        do {
            let snapshot = try await service.saveAvailability(operation)
            guard generation == identity, !Task.isCancelled else { return }
            guard snapshot.pollId == pollId, snapshot.participantId == participantId else { throw AvailabilityCommandError.invalidRequest }
            self.saved = snapshot
            pending = nil
            didSave = true
            // An edit made while the save ran remains a draft even though the submitted operation succeeded.
            if answers == operation.responses && trimmedComment == operation.comment { adoptDraft(snapshot) }
            retainDraft()
        } catch {
            guard generation == identity, !Task.isCancelled else { return }
            let failure = (error as? AvailabilityCommandError) ?? .transport
            errorMessage = failure.localizedDescription
            if failure == .conflict { needsConflictReview = true; pending = nil }
            if failure == .closed { isClosed = true }
            retainDraft()
        }
    }

    /// Drops the draft's changes, going back to what is saved. Nothing is sent.
    public func revert() {
        guard let saved else { return }
        adoptDraft(saved)
        pending = nil
        didSave = false
        if !needsConflictReview { errorMessage = nil }
        retainDraft()
    }

    /// A saved active poll with a future or removed deadline permits another response attempt.
    /// Keep the draft and retry envelope: the rejected save did not commit responses.
    public func resumeResponses() {
        guard isClosed else { return }
        isClosed = false
        if errorMessage == AvailabilityCommandError.closed.localizedDescription { errorMessage = nil }
    }

    private func adoptDraft(_ snapshot: AvailabilitySnapshot) {
        responses = snapshot.statusesByOption
        notes = snapshot.notesByOption
        comment = snapshot.comment ?? ""
    }

    // MARK: - Saves that outlive the screen

    /// Marks a leave save as this editor's own save while it runs, so the screen can't start
    /// another. Returns the identity `finishLeaveSave` checks.
    func beginLeaveSave() -> UInt64 {
        isSaving = true
        return generation
    }

    /// Records how a leave save, or its Undo, ended in a screen that is still open. `sent` is the
    /// draft as it was sent; an edit made since stays a draft on top of the new version.
    func finishLeaveSave(_ result: Result<AvailabilitySnapshot, AvailabilityCommandError>, sent: SaveAvailabilityRequest, identity: UInt64) {
        guard generation == identity else { return }
        isSaving = false
        switch result {
        case .success(let snapshot):
            saved = snapshot
            if pending?.requestId == sent.requestId { pending = nil }
            if answers == sent.responses && trimmedComment == sent.comment { adoptDraft(snapshot) }
            errorMessage = nil
        case .failure(let failure):
            errorMessage = failure.localizedDescription
            if failure == .conflict { needsConflictReview = true; pending = nil }
        }
        retainDraft()
    }

    /// Sends a save started as the screen closed, then records the result in the kept draft, so
    /// the next visit opens on it. A failure leaves the kept request to retry with its identity.
    public static func finishSave(
        _ request: SaveAvailabilityRequest, accountId: UUID, using service: any PollServiceProtocol
    ) async throws -> AvailabilitySnapshot {
        let running = Task { try await sendLeaveSave(request, accountId: accountId, using: service) }
        leaveSavesInFlight[request.requestId] = running
        defer { leaveSavesInFlight[request.requestId] = nil }
        return try await running.value
    }

    /// Leave saves still running, by request, so a screen reopened meanwhile waits for one
    /// instead of sending the same request alongside it.
    private static var leaveSavesInFlight: [UUID: Task<AvailabilitySnapshot, any Error>] = [:]

    private static func sendLeaveSave(
        _ request: SaveAvailabilityRequest, accountId: UUID, using service: any PollServiceProtocol
    ) async throws -> AvailabilitySnapshot {
        do {
            let snapshot = try await service.saveAvailability(request)
            guard snapshot.pollId == request.pollId, snapshot.participantId == request.participantId else {
                throw AvailabilityCommandError.invalidRequest
            }
            if var kept = recovery(accountId: accountId, pollId: request.pollId), kept.pending?.requestId == request.requestId {
                kept.saved = snapshot
                kept.pending = nil
                kept.responses = snapshot.statusesByOption
                kept.notes = snapshot.notesByOption
                kept.comment = snapshot.comment ?? ""
                store(kept, accountId: accountId, pollId: request.pollId)
            }
            return snapshot
        } catch {
            if (error as? AvailabilityCommandError) == .conflict,
                var kept = recovery(accountId: accountId, pollId: request.pollId), kept.pending?.requestId == request.requestId
            {
                kept.pending = nil
                kept.needsConflictReview = true
                store(kept, accountId: accountId, pollId: request.pollId)
            }
            throw error
        }
    }

    /// Puts back the answers saved before `current`, as a new save on top of it.
    public static func undoSave(
        restoring previous: AvailabilitySnapshot, over current: AvailabilitySnapshot, accountId: UUID,
        using service: any PollServiceProtocol
    ) async throws -> AvailabilitySnapshot {
        let request = SaveAvailabilityRequest(
            pollId: current.pollId,
            responses: previous.answers,
            comment: previous.comment,
            expectedVersion: current.version,
            participantId: current.participantId)
        if var kept = recovery(accountId: accountId, pollId: current.pollId) {
            kept.pending = request
            store(kept, accountId: accountId, pollId: current.pollId)
        }
        return try await finishSave(request, accountId: accountId, using: service)
    }

    private static func recoveryKey(accountId: UUID, pollId: UUID) -> String {
        "availability-recovery.\(accountId.uuidString).\(pollId.uuidString)"
    }

    static func recovery(accountId: UUID, pollId: UUID) -> Recovery? {
        guard let data = recoveryDefaults.data(forKey: recoveryKey(accountId: accountId, pollId: pollId)) else { return nil }
        return try? JSONDecoder().decode(Recovery.self, from: data)
    }

    private static func store(_ recovery: Recovery, accountId: UUID, pollId: UUID) {
        guard let data = try? JSONEncoder().encode(recovery) else { return }
        recoveryDefaults.set(data, forKey: recoveryKey(accountId: accountId, pollId: pollId))
    }
}

extension AvailabilitySnapshot {
    /// The saved answers in the order saves send them, for comparing and resending.
    var answers: [AvailabilityAnswer] {
        responses.map { AvailabilityAnswer(timeOptionId: $0.timeOptionId, status: $0.status, note: $0.note) }
            .sorted { $0.timeOptionId.uuidString < $1.timeOptionId.uuidString }
    }

    var statusesByOption: [UUID: AvailabilityStatus] {
        Dictionary(uniqueKeysWithValues: responses.map { ($0.timeOptionId, $0.status) })
    }

    var notesByOption: [UUID: String] {
        Dictionary(uniqueKeysWithValues: responses.compactMap { value in value.note.map { (value.timeOptionId, $0) } })
    }
}
