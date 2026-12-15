import SwiftUI

/// The Meetful mark: a week of days, with the marigold one most people can make.
struct MeetfulMark: View {
    var size: CGFloat = 40

    var body: some View {
        Canvas { context, canvas in
            let unit = canvas.width / 56
            context.fill(Path(roundedRect: CGRect(origin: .zero, size: canvas), cornerRadius: 16 * unit), with: .color(LogoColors.pine))
            for (x, y) in [(17.0, 21.0), (28, 21), (39, 21), (17, 35), (39, 35)] {
                context.fill(dot(x: x, y: y, radius: 4, unit: unit), with: .color(LogoColors.pineTint))
            }
            context.fill(dot(x: 28, y: 35, radius: 7, unit: unit), with: .color(.mfMarigold))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func dot(x: Double, y: Double, radius: Double, unit: Double) -> Path {
        Path(ellipseIn: CGRect(x: (x - radius) * unit, y: (y - radius) * unit, width: 2 * radius * unit, height: 2 * radius * unit))
    }

    /// The mark keeps its light colors in dark mode, like an app icon.
    private enum LogoColors {
        static let pine = Color.mfPine.resolved(.light)
        static let pineTint = Color.mfPineTint.resolved(.light)
    }
}

/// The Meetful mark beside its name.
struct LogoTitle: View {
    var body: some View {
        HStack(spacing: 12) {
            MeetfulMark(size: 44)
            Text("Meetful")
                .font(.mfDisplay)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private extension Color {
    /// This color as it looks in one appearance.
    func resolved(_ scheme: ColorScheme) -> Color {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        return Color(resolve(in: environment))
    }
}

#Preview {
    LogoTitle()
}
