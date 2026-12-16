import SwiftUI
import Shared

/// What a participant sees once every option is answered: that it's saved, their counts, their
/// answers to change one by one, a comment for the host and the way to the group's results.
struct FinishedAnswersSections: View {
    let model: PollDetailModel
    /// Bumped by Update and Discard, which close the open row and comment field.
    let closedEdits: Int
    let onShowResults: () -> Void

    /// The viewer opened or closed Your answers; until then it follows how they arrived.
    @State private var answersChoice: Bool?
    @State private var openRow: UUID?
    @State private var commentChoice: Bool?
    @AccessibilityFocusState private var heroFocused: Bool

    private var editor: AvailabilityEditor { model.editor }
    private var pollTimeZone: String? { model.poll?.timezone }

    /// Coming back opens the answers; finishing the stack leaves them closed under the summary.
    private var answersOpen: Bool { answersChoice ?? model.isReturning }

    /// A restored draft with a changed comment shows its field.
    private var commentOpen: Bool {
        commentChoice ?? SwipePoll.commentChanged(editor.comment, editor.saved?.comment)
    }

    /// The finishing save failed, so nothing is saved yet.
    private var finishFailed: Bool { !model.hasSavedResponse && editor.errorMessage != nil && !editor.isSaving }

    var body: some View {
        Section {
            hero
        }
        if !finishFailed {
            Section {
                answersToggle
                if answersOpen {
                    ForEach(model.timeOptions.filter { editor.responses[$0.id] != nil }) { option in
                        answerRow(option)
                    }
                }
            }
            commentSection
            Section {
                Button(action: onShowResults) {
                    Text("See group results").frame(maxWidth: .infinity)
                }
                .meetfulProminentButton()
                .controlSize(.large)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
        }
    }

    // MARK: - Hero

    private var hero: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark")
                .font(.title2.weight(.bold))
                .foregroundStyle(Color.mfOnPine)
                .frame(width: 52, height: 52)
                .background(Color.mfPine, in: Circle())
                .accessibilityHidden(true)
            Text(model.isReturning ? "Your answers are in" : "You filled out every time")
                .font(.mfTitle)
                .foregroundStyle(Color.mfInk)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($heroFocused)
            if finishFailed {
                Text("Couldn't save. Try again")
                    .font(.mfSubheadline)
                    .foregroundStyle(Color.mfDanger)
                Button("Try again") { model.save() }
                    .buttonStyle(.bordered)
                    .tint(Color.mfPine)
            } else if editor.isSaving && !model.hasSavedResponse {
                ProgressView()
            } else {
                Text(subtitle)
                    .font(.mfSubheadline)
                    .foregroundStyle(Color.mfMuted)
                    .multilineTextAlignment(.center)
                chips
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .onAppear { if !model.isReturning { heroFocused = true } }
    }

    private var subtitle: String {
        guard model.isReturning else { return String(localized: "Your availability is saved.") }
        let latest = editor.saved?.responses.map(\.updatedAt).max()
        guard let latest else { return String(localized: "Change any time below.") }
        let date = latest.formatted(.dateTime.month(.abbreviated).day())
        return String(localized: "Saved \(date). Change any time below.")
    }

    private var chips: some View {
        HStack(spacing: 8) {
            ForEach(SwipePoll.counts(editor.responses), id: \.status) { entry in
                Text(chipLabel(entry.status, entry.count))
                    .font(.mfCaption.weight(.semibold))
                    .foregroundStyle(entry.status.stampColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(entry.status.pillBackground, in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func chipLabel(_ status: AvailabilityStatus, _ count: Int) -> String {
        switch status {
        case .available: String(localized: "\(count) available")
        case .maybe: String(localized: "\(count) maybe")
        case .unavailable: String(localized: "\(count) unavailable")
        }
    }

    // MARK: - Answers

    private var answersToggle: some View {
        Button {
            withAnimation { answersChoice = !answersOpen }
            if !answersOpen { openRow = nil }
        } label: {
            HStack {
                Text("Your answers").font(.mfHeading).foregroundStyle(Color.mfInk)
                Spacer()
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(answersOpen ? 90 : 0))
                    .foregroundStyle(Color.mfMuted)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(answersOpen ? Text("Expanded") : Text("Collapsed"))
    }

    @ViewBuilder
    private func answerRow(_ option: PollTimeOption) -> some View {
        let status = editor.responses[option.id] ?? .unavailable
        let saved = editor.savedResponses[option.id]
        let edited = saved != nil && saved != status
        let date = TimeOptionLabel.date(of: option, pollTimeZone: pollTimeZone, now: model.now)
        let time = TimeOptionLabel.time(of: option)
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation { openRow = openRow == option.id ? nil : option.id }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(date).font(.mfBody.weight(.semibold)).foregroundStyle(Color.mfInk)
                        Text(time).font(.mfFootnote).foregroundStyle(Color.mfMuted)
                        if edited, let saved {
                            Text("Edited · was \(saved.swipeLabel)")
                                .font(.mfCaption)
                                .foregroundStyle(Color.mfWarnInk)
                        }
                    }
                    Spacer()
                    Text(status.swipeLabel)
                        .font(.mfCaption.weight(.semibold))
                        .foregroundStyle(status.stampColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(status.pillBackground, in: Capsule())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(rowLabel(date: date, time: time, status: status, saved: edited ? saved : nil)))
            .accessibilityValue(openRow == option.id ? Text("Expanded") : Text("Collapsed"))
            .accessibilityHint(Text("Changes this answer"))

            if openRow == option.id {
                HStack(spacing: 8) {
                    ForEach([AvailabilityStatus.available, .maybe, .unavailable], id: \.self) { choice in
                        choiceButton(choice, selected: choice == status, optionId: option.id)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Answer for \(date)"))
            }
        }
        .padding(.vertical, 4)
    }

    private func rowLabel(date: String, time: String, status: AvailabilityStatus, saved: AvailabilityStatus?) -> String {
        if let saved {
            return String(localized: "\(date), \(time): \(status.swipeLabel). Edited, was \(saved.swipeLabel).")
        }
        return String(localized: "\(date), \(time): \(status.swipeLabel)")
    }

    private func choiceButton(_ choice: AvailabilityStatus, selected: Bool, optionId: UUID) -> some View {
        Button {
            model.pick(choice, for: optionId)
            let count = model.unsavedChangeCount
            AccessibilityNotification.Announcement(
                "\(choice.swipeLabel). \(UnsavedChanges.label(count))").post()
        } label: {
            Text(choice.swipeLabel)
                .font(.mfSubheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? choice.stampColor : Color.mfInk)
                .background(selected ? choice.pillBackground : Color.mfSunken, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(selected ? choice.stampColor : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .disabled(!model.canChangeAnswers)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Comment

    @ViewBuilder
    private var commentSection: some View {
        let saved = editor.saved?.comment
        Section {
            if commentOpen {
                VStack(alignment: .leading, spacing: 6) {
                    TextField(
                        String(localized: "Comment for \(model.hostName)"),
                        text: Binding(get: { editor.comment }, set: { model.updateComment($0) }),
                        axis: .vertical
                    )
                    .lineLimit(3...3)
                    .disabled(!model.canChangeAnswers)
                    if editor.comment.count >= 450 {
                        Text("\(editor.comment.count)/\(PollDetailModel.maxCommentLength)")
                            .font(.mfCaption)
                            .foregroundStyle(editor.comment.count >= PollDetailModel.maxCommentLength ? Color.mfDanger : Color.mfMuted)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            } else if let saved, !saved.isEmpty {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your comment").font(.mfCaption.weight(.semibold)).foregroundStyle(Color.mfMuted)
                        Text(saved).font(.mfBody).foregroundStyle(Color.mfInk)
                    }
                    Spacer()
                    Button("Edit") { commentChoice = true }
                        .accessibilityLabel(Text("Edit your comment"))
                        .disabled(!model.canChangeAnswers)
                }
            } else {
                Button("Add a comment", systemImage: "plus") { commentChoice = true }
                    .disabled(!model.canChangeAnswers)
            }
        }
        .onChange(of: closedEdits) { commentChoice = nil; openRow = nil }
    }
}

/// "1 unsaved change", "3 unsaved changes".
enum UnsavedChanges {
    static func label(_ count: Int) -> String {
        count == 1 ? String(localized: "1 unsaved change") : String(localized: "\(count) unsaved changes")
    }
}
