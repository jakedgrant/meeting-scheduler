import SwiftUI
import Shared

/// One time option as a card in the stack.
struct SwipeCard: Identifiable, Equatable {
    let id: UUID
    /// "Friday".
    let weekday: String
    /// "Jan 15".
    let date: String
    /// "7–8:30 PM" or "All day".
    let time: String
    /// "1 hr 30 min", or nil for an all-day option.
    let length: String?
    /// "Friday, January 15, 7–8:30 PM", as buttons and announcements name the option.
    let spokenName: String
    let calendar: CardCalendar

    init(option: PollTimeOption, pollTimeZone: String?, calendar: CardCalendar) {
        id = option.id
        let day = option.displayDate(pollTimeZone: pollTimeZone, calendar: .current)
        weekday = day.formatted(.dateTime.weekday(.wide))
        date = day.formatted(.dateTime.month(.abbreviated).day())
        time = TimeOptionLabel.time(of: option)
        length = option.isAllDay ? nil : SwipePoll.durationLabel(from: option.startTime, to: option.endTime)
        spokenName = "\(day.formatted(.dateTime.weekday(.wide).month(.wide).day())), \(time)"
        self.calendar = calendar
    }
}

/// The stack of cards a participant answers by swiping: right for Available, left for
/// Unavailable and up for Maybe, or with the buttons under it.
struct SwipeCardStack: View {
    /// The cards still to answer, top first.
    let cards: [SwipeCard]
    let total: Int
    /// The top card's position among all options, counted from 1.
    let position: (UUID) -> Int
    let onAnswer: (AvailabilityStatus) -> Void
    let onSkip: () -> Void

    @State private var offset = CGSize.zero
    @State private var flying: AvailabilityStatus?
    /// Bumped as a drag crosses the threshold, for the haptic.
    @State private var thresholdCrossings = 0
    @State private var pastThreshold = false
    @State private var answers = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let flyDuration = 0.26
    private static let reducedFlyDuration = 0.15

    var body: some View {
        VStack(spacing: 20) {
            ZStack {
                ForEach(Array(cards.prefix(3).enumerated().reversed()), id: \.element.id) { index, card in
                    cardView(card, depth: index)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 28)

            buttons
            Button("Skip for now", action: skip)
                .font(.mfSubheadline.weight(.semibold))
                .foregroundStyle(Color.mfMuted)
                .frame(minHeight: 44)
                .disabled(flying != nil)

            gestureKey
        }
        .sensoryFeedback(.impact(weight: .light), trigger: thresholdCrossings)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: answers)
    }

    // MARK: - Cards

    @ViewBuilder
    private func cardView(_ card: SwipeCard, depth: Int) -> some View {
        let isTop = depth == 0
        let progress = SwipePoll.progress(dx: offset.width, dy: offset.height)
        let leading = SwipePoll.leading(dx: offset.width, dy: offset.height)
        // Each card behind sits 14 points lower and smaller, moving up as the top card leaves.
        let step = isTop ? 0 : Double(depth) - progress.promote
        let scale = reduceMotion ? 1 : 1 - 0.05 * step
        SwipeCardFace(card: card, position: position(card.id), total: total, leading: isTop ? leading : nil,
                      stamp: isTop ? progress.stamp : 0, tint: isTop ? progress.tint : 0)
            .scaleEffect(scale, anchor: .bottom)
            .offset(y: 14 * step)
            .offset(isTop ? offset : .zero)
            .rotationEffect(
                .degrees(isTop && !reduceMotion ? offset.width / 18 : 0), anchor: UnitPoint(x: 0.5, y: 0.85))
            .opacity(isTop && reduceMotion && flying != nil ? 0 : 1)
            .allowsHitTesting(isTop && flying == nil)
            .accessibilityHidden(!isTop)
            .highPriorityGesture(drag, isEnabled: isTop)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isTop ? .isSummaryElement : [])
            .accessibilityHint(isTop ? Text("Choose Available, Maybe or Unavailable from the actions.") : Text(verbatim: ""))
            .accessibilityAction(named: Text("Available")) { answer(.available) }
            .accessibilityAction(named: Text("Maybe")) { answer(.maybe) }
            .accessibilityAction(named: Text("Unavailable")) { answer(.unavailable) }
            .accessibilityAction(named: Text("Skip for now")) { skip() }
    }

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                guard flying == nil else { return }
                offset = value.translation
                let past = SwipePoll.answer(dx: offset.width, dy: offset.height) != nil
                if past && !pastThreshold { thresholdCrossings += 1 }
                pastThreshold = past
            }
            .onEnded { value in
                guard flying == nil else { return }
                pastThreshold = false
                if let status = SwipePoll.answer(dx: value.translation.width, dy: value.translation.height) {
                    fly(status)
                } else {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.7)) {
                        offset = .zero
                    }
                }
            }
    }

    /// Records an answer from a button or an accessibility action: the card flies off the same way.
    private func answer(_ status: AvailabilityStatus) {
        guard flying == nil, !cards.isEmpty else { return }
        fly(status)
    }

    private func fly(_ status: AvailabilityStatus) {
        let target: CGSize = switch status {
        case .available: CGSize(width: 560, height: offset.height)
        case .unavailable: CGSize(width: -560, height: offset.height)
        case .maybe: CGSize(width: offset.width, height: -900)
        }
        let animation: Animation = reduceMotion
            ? .easeOut(duration: Self.reducedFlyDuration) : .easeIn(duration: Self.flyDuration)
        // With reduced motion the card fades where it is, since the opacity reads `flying`.
        withAnimation(animation) {
            flying = status
            if !reduceMotion { offset = target }
        } completion: {
            // The next card takes the top without animating in.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                offset = .zero
                flying = nil
                answers += 1
                onAnswer(status)
            }
        }
    }

    private func skip() {
        guard flying == nil else { return }
        offset = .zero
        onSkip()
    }

    // MARK: - Controls

    private var buttons: some View {
        HStack(spacing: 28) {
            roundButton(.unavailable, symbol: "xmark", label: "Unavailable", color: .mfUnavailableInk)
            roundButton(.maybe, symbol: "questionmark", label: "Maybe", color: .mfMaybeInk)
            roundButton(.available, symbol: "checkmark", label: "Available", color: .mfPine)
        }
    }

    private func roundButton(_ status: AvailabilityStatus, symbol: String, label: LocalizedStringKey, color: Color) -> some View {
        VStack(spacing: 6) {
            Button {
                answer(status)
            } label: {
                Image(systemName: symbol)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(color)
                    .frame(width: 60, height: 60)
                    .background(Color.mfCard, in: Circle())
                    .overlay(Circle().strokeBorder(Color.mfLine, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(flying != nil || cards.isEmpty)
            .accessibilityLabel(Text("\(Text(label)) for \(cards.first?.spokenName ?? "")"))
            Text(label)
                .font(.mfCaption.weight(.semibold))
                .foregroundStyle(Color.mfMuted)
                .accessibilityHidden(true)
        }
    }

    /// What each direction means, for sighted people; the buttons and actions say it to everyone else.
    private var gestureKey: some View {
        HStack(spacing: 16) {
            Label("Unavailable", systemImage: "arrow.left")
            Label("Maybe", systemImage: "arrow.up")
            Label {
                Text("Available")
            } icon: {
                Image(systemName: "arrow.right")
            }
            .labelStyle(TrailingIconLabelStyle())
        }
        .font(.mfCaption)
        .foregroundStyle(Color.mfMuted)
        .accessibilityHidden(true)
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}

// MARK: - SwipeCardFace

/// A card's face: the option's day and time, its calendar, and while dragged the stamp of the
/// answer it leans toward.
private struct SwipeCardFace: View {
    let card: SwipeCard
    let position: Int
    let total: Int
    let leading: AvailabilityStatus?
    let stamp: Double
    let tint: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Option \(position) of \(total)")
                .font(.mfCaption.weight(.semibold))
                .foregroundStyle(Color.mfMuted)
            Text(card.weekday)
                .font(.mfDisplay)
                .foregroundStyle(Color.mfInk)
            Text(card.date)
                .font(.mfTitle)
                .foregroundStyle(Color.mfInk)
            HStack(spacing: 8) {
                Text(card.time)
                if let length = card.length {
                    Text("·").accessibilityHidden(true)
                    Text(length)
                }
            }
            .font(.mfBody)
            .foregroundStyle(Color.mfMuted)
            CardCalendarSection(calendar: card.calendar)
                .padding(.top, 10)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: MeetfulRadius.card)
                .fill(Color.mfCard)
                .overlay {
                    if let leading {
                        RoundedRectangle(cornerRadius: MeetfulRadius.card).fill(leading.stampColor.opacity(tint))
                    }
                }
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
        .overlay(alignment: leading == .unavailable ? .topTrailing : .topLeading) {
            if let leading {
                StampView(status: leading)
                    .opacity(stamp)
                    .padding(18)
                    .frame(maxWidth: leading == .maybe ? .infinity : nil)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct StampView: View {
    let status: AvailabilityStatus

    var body: some View {
        Text(status.stampLabel)
            .font(.mfHeading.weight(.heavy))
            .foregroundStyle(status.stampColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(status.stampColor, lineWidth: 3))
            .rotationEffect(.degrees(status.stampAngle))
    }
}

extension AvailabilityStatus {
    /// "Available", "Maybe" or "Unavailable", as the swipe flow names answers.
    var swipeLabel: String {
        switch self {
        case .available: String(localized: "Available")
        case .maybe: String(localized: "Maybe")
        case .unavailable: String(localized: "Unavailable")
        }
    }

    fileprivate var stampLabel: String { swipeLabel.uppercased(with: .current) }

    /// The ink of an answer's stamp, pill text and buttons.
    var stampColor: Color {
        switch self {
        case .available: .mfPine
        case .maybe: .mfMaybeInk
        case .unavailable: .mfUnavailableInk
        }
    }

    /// The light background of an answer's pill.
    var pillBackground: Color {
        switch self {
        case .available: .mfYesTint
        case .maybe: .mfMaybeTint
        case .unavailable: .mfSunken
        }
    }

    fileprivate var stampAngle: Double {
        switch self {
        case .available: -8
        case .unavailable: 8
        case .maybe: -4
        }
    }
}

// MARK: - CardCalendarSection

/// What the participant's calendars say about the option: free, the events in the way, or that
/// they couldn't be checked. Conflicts are information only.
struct CardCalendarSection: View {
    let calendar: CardCalendar
    @State private var shimmer = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch calendar {
        case .hidden:
            EmptyView()
        case .loading:
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4).fill(Color.mfSunken).frame(width: 120, height: 12)
                RoundedRectangle(cornerRadius: 4).fill(Color.mfSunken).frame(height: 32)
            }
            .opacity(shimmer ? 0.5 : 1)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever()) { shimmer = true }
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Checking your calendar"))
        case .unchecked:
            Text("Couldn't check your calendar")
                .font(.mfFootnote)
                .foregroundStyle(Color.mfMuted)
        case .free:
            VStack(alignment: .leading, spacing: 6) {
                heading(String(localized: "Your calendar"))
                VStack(alignment: .leading, spacing: 2) {
                    Text("You're free").font(.mfSubheadline.weight(.semibold)).foregroundStyle(Color.mfPine)
                    Text("Nothing on your calendars then").font(.mfFootnote).foregroundStyle(Color.mfMuted)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.mfPineTint, in: RoundedRectangle(cornerRadius: 10))
            }
        case .busy(let rows):
            VStack(alignment: .leading, spacing: 6) {
                heading(rows.count == 1
                    ? String(localized: "1 conflict on your calendar")
                    : String(localized: "\(rows.count) conflicts on your calendar"))
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.mfSubheadline.weight(.semibold)).foregroundStyle(Color.mfInk)
                        Text(row.detail).font(.mfFootnote).foregroundStyle(Color.mfMuted)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.mfWarnBg, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.mfCaption.weight(.semibold))
            .foregroundStyle(Color.mfMuted)
    }
}

/// An answer as a small colored capsule: "Available", "3 maybe", "You: Unavailable".
struct StatusPill: View {
    let text: String
    let status: AvailabilityStatus

    var body: some View {
        Text(text)
            .font(.mfCaption.weight(.semibold))
            .foregroundStyle(status.stampColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(status.pillBackground, in: Capsule())
    }
}
