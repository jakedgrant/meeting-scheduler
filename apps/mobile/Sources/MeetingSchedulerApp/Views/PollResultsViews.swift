import SwiftUI
import Shared

// MARK: - PollResultRow

/// One option on the Results tab: its date and time, the tally and counts, and a Pick button for
/// the host. The best day also shows who said yes and a full-width Pick this day.
struct PollResultRow: View {
    let option: PollTimeOption
    let pollTimeZone: String
    let now: Date
    let summary: ResponseSummary
    let isBest: Bool
    let yesNames: [String]
    /// Nil when the viewer can't pick the day.
    let onPick: (() -> Void)?
    /// True while another command runs, or the poll is loading.
    let isPickDisabled: Bool
    let onShowResponses: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Button(action: onShowResponses) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dateText)
                            .font(isBest ? .mfHeading : .mfBody)
                            .fontWeight(isBest ? .bold : .semibold)
                        Text(TimeOptionLabel.time(of: option))
                            .font(.mfSubheadline)
                            .foregroundStyle(Color.mfMuted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows everyone's responses")

                if isBest {
                    Text("Best day")
                        .font(.mfCaption)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.mfInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.mfWarnBg, in: Capsule())
                } else if let onPick {
                    Button("Pick", action: onPick)
                        .buttonStyle(.bordered)
                        .tint(Color.mfPine)
                        .disabled(isPickDisabled)
                        .accessibilityLabel(Text("Pick \(dateText), \(TimeOptionLabel.time(of: option))"))
                }
            }

            ResponseTallyBar(summary: summary)

            Text(summary.countsLabel)
                .font(isBest ? .mfSubheadline : .mfFootnote)
                .foregroundStyle(isBest ? Color.mfInk : Color.mfMuted)
                // The tally bar already reads these counts aloud.
                .accessibilityHidden(true)

            if isBest {
                if !yesNames.isEmpty {
                    YesFaces(names: yesNames)
                }
                if let onPick {
                    Button(action: onPick) {
                        Text("Pick this day")
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel(Text("Pick this day, \(dateText), \(TimeOptionLabel.time(of: option))"))
                    .meetfulProminentButton()
                    .controlSize(.large)
                    .disabled(isPickDisabled)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private var dateText: String {
        TimeOptionLabel.date(of: option, pollTimeZone: pollTimeZone, now: now)
    }
}

/// The first letters of up to four people who said yes, then how many more.
private struct YesFaces: View {
    let names: [String]

    @ScaledMetric(relativeTo: .caption) private var diameter = 28.0

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(names.prefix(4).enumerated()), id: \.offset) { _, name in
                Text(String(name.prefix(1)).uppercased())
                    .font(.mfCaption)
                    .fontWeight(.bold)
                    .foregroundStyle(Color.mfOnYes)
                    .frame(width: diameter, height: diameter)
                    .background(Color.mfYes, in: Circle())
            }
            if names.count > 4 {
                Text("+\(names.count - 4) more")
                    .font(.mfFootnote)
                    .foregroundStyle(Color.mfMuted)
                    .padding(.leading, 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Yes: \(names.formatted(.list(type: .and)))"))
    }
}

// MARK: - FinalDayCard

/// "It's set": the day picked on pine, with a date tile, the time and place, and who can come.
struct FinalDayCard: View {
    let event: DeviceCalendarEvent
    /// Nil when the picked day is no longer one of the options.
    let summary: ResponseSummary?
    /// For the year, shown only when the day is not in the current year.
    let now: Date

    @ScaledMetric(relativeTo: .title) private var tileWidth = 64.0

    private var day: Date { event.allDayDate?.pickerDate() ?? event.start }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.mfMarigold)
                    .frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text("It's set")
                    .font(.mfSubheadline)
                    .fontWeight(.bold)
            }

            HStack(spacing: 14) {
                VStack(spacing: 0) {
                    Text(day.formatted(.dateTime.month(.abbreviated)).localizedUppercase)
                        .font(.mfCaption)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.mfPine)
                    Text(day.formatted(.dateTime.day()))
                        .font(.mfTitle)
                        .fontWeight(.heavy)
                        .foregroundStyle(Color.mfInk)
                }
                .frame(minWidth: tileWidth, minHeight: tileWidth)
                .background(Color.mfCard, in: RoundedRectangle(cornerRadius: MeetfulRadius.button))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(day.formatted(dayStyle))
                        .font(.mfTitle)
                    Text(detail)
                        .font(.mfSubheadline)
                }
            }

            if let summary {
                Text(summary.maybe > 0
                    ? "\(summary.available) can come, \(summary.maybe) maybe."
                    : "\(summary.available) can come.")
                    .font(.mfSubheadline)
            }
        }
        .foregroundStyle(Color.mfOnPine)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.mfPine, in: RoundedRectangle(cornerRadius: MeetfulRadius.card))
        .accessibilityElement(children: .combine)
    }

    private var dayStyle: Date.FormatStyle {
        let style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        let calendar = Calendar.current
        return calendar.component(.year, from: day) == calendar.component(.year, from: now) ? style : style.year()
    }

    /// "7–8:30 PM · Dana's house".
    private var detail: String {
        let time = event.allDayDate == nil
            ? TimeOptionLabel.timeRange(from: event.start, to: event.end)
            : String(localized: "All day")
        return [time, event.location].compactMap { $0 }.joined(separator: " · ")
    }
}
