import SwiftUI
import Shared

// MARK: - ResultsLayout

/// How the Results tab shows the options. The choice is kept on the device.
enum ResultsLayout: String {
    /// Every option, best first.
    case list
    /// The heat map, by day.
    case calendar
}

/// "By day" or "Best first", then the List and Calendar pills.
struct ResultsLayoutPicker: View {
    @Binding var layout: ResultsLayout

    var body: some View {
        HStack(spacing: 8) {
            (layout == .calendar ? Text("By day") : Text("Best first"))
                .font(.mfCaption)
                .fontWeight(.semibold)
                .textCase(.uppercase)
                .tracking(0.7)
                .foregroundStyle(Color.mfMuted)
                .frame(maxWidth: .infinity, alignment: .leading)
            pill("List", for: .list)
            pill("Calendar", for: .calendar)
        }
    }

    private func pill(_ title: LocalizedStringKey, for value: ResultsLayout) -> some View {
        let isSelected = layout == value
        return Button {
            layout = value
        } label: {
            Text(title)
                .font(.mfSubheadline)
                .fontWeight(.semibold)
                .foregroundStyle(Color.mfInk)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(isSelected ? Color.mfPineTint : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(isSelected ? Color.mfPine : Color.mfField, lineWidth: 1.5))
                // A 44-point target around the 36-point pill.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - ResultsHeatMap

/// The key, then the weeks with options, each day shaded by how many can make its best time.
/// Tapping a day selects it for the card below.
struct ResultsHeatMap: View {
    let results: ResultsCalendar
    @Binding var selection: CalendarDay

    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var rotor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HeatMapKey(results: results)
            if !results.hasAnswers {
                Text("No one has answered yet")
                    .font(.mfSubheadline)
                    .fontWeight(.semibold)
            }
            VStack(spacing: 5) {
                ForEach(Array(results.rows.enumerated()), id: \.element.id) { index, row in
                    rowView(row, isFirst: index == 0)
                }
            }
            .accessibilityRotor("Best days") {
                ForEach(results.bestDays) { day in
                    AccessibilityRotorEntry(Text(results.accessibilityLabel(for: day)), id: day.date, in: rotor)
                }
            }
            (typeSize.isAccessibilitySize
                ? Text("Tap a day to see all its times.")
                : Text("The big number is how many of \(results.rosterCount) said yes to each day's best time. Tap a day to see all its times."))
                .font(.mfCaption)
                .foregroundStyle(Color.mfMuted)
        }
    }

    @ViewBuilder
    private func rowView(_ row: ResultsCalendar.Row, isFirst: Bool) -> some View {
        switch row {
        case .header(let month, let nextMonth):
            monthHeader(month, nextMonth: nextMonth, isFirst: isFirst)
        case .week(_, let slots):
            if typeSize.isAccessibilitySize {
                // At accessibility sizes the grid can't fit, so each day gets a row of its own.
                ForEach(slots.compactMap(\.day)) { day in
                    HeatMapDayRow(day: day, results: results, isSelected: day.date == selection) { selection = day.date }
                        .accessibilityRotorEntry(id: day.date, in: rotor)
                }
            } else {
                HStack(spacing: 5) {
                    ForEach(slots, id: \.date) { slot in
                        slotView(slot)
                    }
                }
                // Every place in the week takes the height of its tallest day, which grows with
                // the text size.
                .fixedSize(horizontal: false, vertical: true)
            }
        case .gap(_, let weeks):
            Text("\(weeks) weeks with no times")
                .font(.mfFootnote)
                .foregroundStyle(Color.mfMuted)
                .frame(maxWidth: .infinity, minHeight: 32)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.mfLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
    }

    /// The month's name, or "March 2027 – April 2027" when the week below starts the next one too,
    /// and above the first week also the best-day sign and the weekday letters.
    private func monthHeader(_ month: CalendarDay, nextMonth: CalendarDay?, isFirst: Bool) -> some View {
        let name = { (month: CalendarDay) in month.start(in: .current).formatted(.dateTime.month(.wide).year()) }
        return VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(nextMonth.map { "\(name(month)) – \(name($0))" } ?? name(month))
                    .font(.mfHeading)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if isFirst, !results.bestDays.isEmpty {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.mfMarigold, lineWidth: 2)
                            .frame(width: 12, height: 12)
                        (results.hasTiedBestDays ? Text("Tied best day") : Text("Best day"))
                            .font(.mfCaption)
                            .foregroundStyle(Color.mfMuted)
                    }
                    .accessibilityHidden(true)
                }
            }
            if isFirst, !typeSize.isAccessibilitySize {
                HStack(spacing: 5) {
                    ForEach(Array(weekdayLetters.enumerated()), id: \.offset) { _, letter in
                        Text(letter)
                            .font(.mfCaption)
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.mfMuted)
                            .frame(maxWidth: .infinity)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.top, isFirst ? 0 : 8)
    }

    @ViewBuilder
    private func slotView(_ slot: ResultsCalendar.Slot) -> some View {
        switch slot {
        case .options(let day):
            HeatMapCell(
                day: day,
                rosterCount: results.rosterCount,
                isSelected: day.date == selection,
                accessibilityLabel: results.accessibilityLabel(for: day)
            ) {
                selection = day.date
            }
            .accessibilityRotorEntry(id: day.date, in: rotor)
        case .noOptions(let date):
            // A date in the poll's span with nothing to pick: drawn, but not a stop for VoiceOver.
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.mfLine, lineWidth: 1)
                .overlay(alignment: .topLeading) {
                    Text("\(date.day)")
                        .font(.mfCaption)
                        .foregroundStyle(Color.mfMuted.opacity(0.7))
                        .padding(.top, 4)
                        .padding(.leading, 6)
                }
                .frame(maxWidth: .infinity, minHeight: HeatMapCell.minHeight, maxHeight: .infinity)
                .accessibilityHidden(true)
        case .outside:
            Color.clear
                .frame(maxWidth: .infinity, minHeight: HeatMapCell.minHeight, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }

    /// One letter per weekday from the weekday the weeks start on: "S M T W T F S".
    private var weekdayLetters: [String] {
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        let first = results.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }
}

// MARK: - Heat colors

extension ResultsCalendar.Level {
    var fill: Color {
        switch self {
        case .none: .mfHeat0
        case .few: .mfHeat1
        case .some: .mfHeat2
        case .most: .mfHeat3
        case .everyone: .mfHeat4
        }
    }

    var ink: Color {
        switch self {
        case .none: .mfOnHeat0
        case .few: .mfOnHeat1
        case .some: .mfOnHeat2
        case .most: .mfOnHeat3
        case .everyone: .mfOnHeat4
        }
    }
}

/// A cell's own border: always on level 0, which sits close to the paper, and on every cell when
/// the reader asks for more contrast or for differences that don't rely on color.
private struct HeatBorder: ViewModifier {
    let level: ResultsCalendar.Level
    let cornerRadius: CGFloat

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let strong = differentiateWithoutColor || contrast == .increased
        content.overlay {
            if strong || level == .none {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(strong ? Color.mfInk : Color.mfField, lineWidth: 1)
            }
        }
    }
}

private extension View {
    /// A heat map day reads as one button: its whole label, and whether it's the day in the card.
    func heatMapDayAccessibility(label: String, isSelected: Bool) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(label))
            .accessibilityHint("Shows all times for this day")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - HeatMapKey

/// A swatch per level, labeled with the yes counts it covers in this poll.
private struct HeatMapKey: View {
    let results: ResultsCalendar

    var body: some View {
        let key = results.key
        HStack(alignment: .top, spacing: 4) {
            ForEach(key, id: \.level) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Capsule()
                        .fill(entry.level.fill)
                        .frame(height: 10)
                        .modifier(HeatBorder(level: entry.level, cornerRadius: 5))
                    Text(entry.label)
                        .font(.mfCaption)
                        .foregroundStyle(Color.mfMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Key, how many said yes to each day's best time: \(key.map(\.label).formatted(.list(type: .and)))"))
    }
}

// MARK: - HeatMapCell

/// One day in the grid: its date, the yes count at its best time, that time, and a star on the
/// best day or how many more times it has.
private struct HeatMapCell: View {
    static let minHeight: CGFloat = 58

    let day: ResultsCalendar.Day
    let rosterCount: Int
    let isSelected: Bool
    let accessibilityLabel: String
    let action: () -> Void

    @ScaledMetric(relativeTo: .footnote) private var height = HeatMapCell.minHeight

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    Text("\(day.date.day)")
                        .fontWeight(.semibold)
                    Spacer(minLength: 2)
                    if day.isBest {
                        Image(systemName: "star.fill")
                            .imageScale(.small)
                    } else if day.entries.count > 1 {
                        Text("+\(day.entries.count - 1)")
                            .fontWeight(.bold)
                    }
                }
                .font(.mfCaption)
                Spacer(minLength: 0)
                Text("\(day.best.summary.available)/\(rosterCount)")
                    .font(MeetfulFonts.display(size: 17, weight: .heavy, relativeTo: .footnote))
                Spacer(minLength: 0)
                Text(TimeOptionLabel.compactStart(of: day.best.option))
                    .font(.mfCaption)
                    .fontWeight(.medium)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: .infinity)
            .foregroundStyle(day.level.ink)
            .background(day.level.fill, in: RoundedRectangle(cornerRadius: 10))
            .modifier(HeatBorder(level: day.level, cornerRadius: 10))
            .overlay {
                if day.isBest {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.mfMarigold, lineWidth: 2.5)
                }
            }
            .overlay {
                if isSelected {
                    // Outside the cell with a gap, so it reads apart from the best day's ring.
                    RoundedRectangle(cornerRadius: 13)
                        .strokeBorder(Color.mfPine, lineWidth: 2)
                        .padding(-4)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .heatMapDayAccessibility(label: accessibilityLabel, isSelected: isSelected)
    }
}

// MARK: - HeatMapDayRow

/// A day at accessibility text sizes, where the grid can't fit: its shade as a leading swatch,
/// then the date, the best time and its yes count.
private struct HeatMapDayRow: View {
    let day: ResultsCalendar.Day
    let results: ResultsCalendar
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(day.level.fill)
                    .frame(width: 32, height: 32)
                    .modifier(HeatBorder(level: day.level, cornerRadius: 8))
                    .overlay {
                        if day.isBest {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(Color.mfMarigold, lineWidth: 2.5)
                            Image(systemName: "star.fill")
                                .font(.mfCaption)
                                .foregroundStyle(day.level.ink)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.date.start(in: .current).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(.mfBody)
                        .fontWeight(.semibold)
                    Text(detail)
                        .font(.mfFootnote)
                        .foregroundStyle(Color.mfMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .background(isSelected ? Color.mfPineTint : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .heatMapDayAccessibility(label: results.accessibilityLabel(for: day), isSelected: isSelected)
    }

    /// "7 of 9 yes · 7 PM", then "· 3 times" when the day has more than one.
    private var detail: String {
        let best = String(localized: "\(day.best.summary.available) of \(results.rosterCount) yes · \(TimeOptionLabel.compactStart(of: day.best.option))",
            comment: "A heat map day at large text sizes: the yes count at its best time, then that time")
        guard day.entries.count > 1 else { return best }
        return String(localized: "\(best) · \(day.entries.count) times", comment: "A heat map day's best count and time, then how many times it has")
    }
}

// MARK: - ResultsDayCard

/// The day picked on the heat map: every time it has, best first, each with its tally and why it
/// ranks lower. The host picks a time here.
struct ResultsDayCard: View {
    let day: ResultsCalendar.Day
    let isTiedBest: Bool
    let pollTimeZone: String
    let now: Date
    /// Nil when the viewer can't pick the day.
    let onPick: ((PollTimeOption) -> Void)?
    /// True while another command runs, or the poll is loading.
    let isPickDisabled: Bool
    let onShowResponses: (PollTimeOption) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sideBySide {
                Text(dateText)
                    .font(.mfTitle)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if day.isBest {
                    Label {
                        isTiedBest ? Text("Tied best day") : Text("Best day")
                    } icon: {
                        Image(systemName: "star.fill")
                    }
                    .font(.mfCaption)
                    .fontWeight(.bold)
                    .foregroundStyle(Color.mfWarnInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.mfWarnBg, in: Capsule())
                } else {
                    (day.entries.count == 1 ? Text("1 time") : Text("\(day.entries.count) times"))
                        .font(.mfFootnote)
                        .foregroundStyle(Color.mfMuted)
                }
            }

            ForEach(Array(day.entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { Divider() }
                entryRow(entry, isDayBest: index == 0)
            }

            if let onPick {
                Button {
                    onPick(day.best.option)
                } label: {
                    // The label names the time and date, so at large text it wraps rather
                    // than cutting off.
                    Text(pickLabel)
                        .lineLimit(nil)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                }
                .meetfulProminentButton()
                .controlSize(.large)
                .disabled(isPickDisabled)
            }
        }
        .padding(.vertical, 6)
    }

    private func entryRow(_ entry: ResultsCalendar.Entry, isDayBest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                onShowResponses(entry.option)
            } label: {
                sideBySide {
                    Text(TimeOptionLabel.time(of: entry.option))
                        .font(.mfBody)
                        .fontWeight(.bold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let note = isDayBest ? bestNote : day.comparison(of: entry) {
                        Text(note)
                            .font(.mfCaption)
                            .foregroundStyle(Color.mfMuted)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows everyone's responses")

            ResponseTallyBar(summary: entry.summary)

            sideBySide(alignment: .center) {
                Text(entry.summary.countsLabel)
                    .font(.mfFootnote)
                    .foregroundStyle(Color.mfMuted)
                    // The tally bar already reads these counts aloud.
                    .accessibilityHidden(true)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !isDayBest, let onPick {
                    Button("Pick") { onPick(entry.option) }
                        .buttonStyle(.bordered)
                        .tint(Color.mfPine)
                        .disabled(isPickDisabled)
                        .accessibilityLabel(Text("Pick \(dateText), \(TimeOptionLabel.time(of: entry.option))"))
                }
            }
        }
    }

    /// A row whose leading view fills the width, pushing the rest to the end; at accessibility
    /// sizes the views stack, since side by side they would cut each other off.
    @ViewBuilder
    private func sideBySide(
        alignment: VerticalAlignment = .firstTextBaseline,
        @ViewBuilder content: () -> some View
    ) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6, content: content)
        } else {
            HStack(alignment: alignment, spacing: 8, content: content)
        }
    }

    /// Only a day with more than one time says which is best.
    private var bestNote: String? {
        day.entries.count > 1
            ? String(localized: "This day's best time", comment: "Marks the first time in a heat map day's card when the day has several")
            : nil
    }

    private var dateText: String {
        TimeOptionLabel.date(of: day.best.option, pollTimeZone: pollTimeZone, now: now)
    }

    /// "Pick 7–8:30 PM, Thu, Jan 14", or "Pick Thu, Jan 14" for an all-day option.
    private var pickLabel: String {
        let option = day.best.option
        guard !option.isAllDay else { return String(localized: "Pick \(dateText)", comment: "Picks an all-day option; the date") }
        return String(
            localized: "Pick \(TimeOptionLabel.time(of: option)), \(dateText)",
            comment: "Picks a day's best time; the time range, then the date")
    }
}
