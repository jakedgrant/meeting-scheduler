import Foundation

/// A save started as the participant left the poll screen with unsaved changes.
public struct LeaveSave: Sendable {
    /// The command, with the identity a retry reuses.
    public let request: SaveAvailabilityRequest
    /// What was saved before, for Undo to put back.
    public let previous: AvailabilitySnapshot
    public let accountId: UUID
    /// Tells the poll screen how the save, or its Undo, ended, for a screen still open under
    /// Group results or the Results tab.
    public let onSettled: @MainActor @Sendable (Result<AvailabilitySnapshot, AvailabilityCommandError>) -> Void

    public init(
        request: SaveAvailabilityRequest, previous: AvailabilitySnapshot, accountId: UUID,
        onSettled: @escaping @MainActor @Sendable (Result<AvailabilitySnapshot, AvailabilityCommandError>) -> Void = { _ in }
    ) {
        self.request = request
        self.previous = previous
        self.accountId = accountId
        self.onSettled = onSettled
    }
}

/// Finishes saves the poll screen started as it closed, and shows how they went in a toast on
/// whatever screen comes next. Leaving never asks; Undo puts the earlier answers back.
@MainActor
@Observable
public final class LeaveSaveCenter {
    public enum Toast: Equatable, Sendable {
        /// "Response updated", with Undo.
        case updated
        /// The Undo went through.
        case undone
        /// The save failed; the draft stays on the device for the next visit.
        case failed(pollId: UUID)
        /// The Undo failed; Undo stays available to try again.
        case undoFailed
    }

    /// How long each toast stays, in seconds.
    public static let updatedDuration: Double = 8
    public static let undoneDuration: Double = 2

    public private(set) var toast: Toast?
    /// Bumped by every toast, so a screen restarts its timer even for a repeated toast.
    public private(set) var toastId = 0
    public private(set) var isUndoing = false
    /// Bumped when a leave save or its Undo saves, so screens showing the group's answers fetch them again.
    public private(set) var savedCount = 0
    private var undoable: Undoable?

    private struct Undoable {
        let previous: AvailabilitySnapshot
        let current: AvailabilitySnapshot
        let accountId: UUID
        let polls: any PollServiceProtocol
        let onSettled: @MainActor @Sendable (Result<AvailabilitySnapshot, AvailabilityCommandError>) -> Void
    }

    public init() {}

    /// Sends the save. With `announces` false, as when the app goes to the background, it saves
    /// without a toast.
    @discardableResult
    public func finish(_ save: LeaveSave, announces: Bool = true, using polls: any PollServiceProtocol) -> Task<Void, Never> {
        Task {
            do {
                let current = try await AvailabilityEditor.finishSave(save.request, accountId: save.accountId, using: polls)
                save.onSettled(.success(current))
                savedCount += 1
                guard announces else { return }
                undoable = Undoable(
                    previous: save.previous, current: current, accountId: save.accountId, polls: polls,
                    onSettled: save.onSettled)
                show(.updated)
            } catch {
                save.onSettled(.failure((error as? AvailabilityCommandError) ?? .transport))
                guard announces else { return }
                undoable = nil
                show(.failed(pollId: save.request.pollId))
            }
        }
    }

    /// Sends the answers saved before the last leave save.
    @discardableResult
    public func undo() -> Task<Void, Never>? {
        guard let undoable, !isUndoing else { return nil }
        isUndoing = true
        return Task {
            defer { isUndoing = false }
            do {
                let restored = try await AvailabilityEditor.undoSave(
                    restoring: undoable.previous, over: undoable.current, accountId: undoable.accountId,
                    using: undoable.polls)
                undoable.onSettled(.success(restored))
                self.undoable = nil
                savedCount += 1
                show(.undone)
            } catch {
                show(.undoFailed)
            }
        }
    }

    /// Hides the toast whose id is `id`, leaving a newer one alone.
    public func dismiss(_ id: Int) {
        guard id == toastId else { return }
        toast = nil
        if !isUndoing { undoable = nil }
    }

    /// Hides the toast for good, as when the participant starts changing answers again.
    public func dismissAll() {
        guard !isUndoing else { return }
        toast = nil
        undoable = nil
    }

    private func show(_ toast: Toast) {
        self.toast = toast
        toastId += 1
    }
}
