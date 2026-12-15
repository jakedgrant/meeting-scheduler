import CoreText
import SwiftUI
import UIKit

/// Meetful's type: Bricolage Grotesque for titles and Inter for everything else, each tied to a
/// system text style so it grows with the reader's text size. Colors and radii are in
/// MeetfulTokens.generated.swift.
extension Font {
    /// Screen titles. Bricolage Grotesque 800, 32 on 38.
    static var mfDisplay: Font { MeetfulFonts.display(size: 32, weight: .heavy, relativeTo: .largeTitle) }
    /// Card and sheet titles. Bricolage Grotesque 700, 22.
    static var mfTitle: Font { MeetfulFonts.display(size: 22, weight: .bold, relativeTo: .title2) }
    /// Section headings. Bricolage Grotesque 700, 18.
    static var mfHeading: Font { MeetfulFonts.display(size: 18, weight: .bold, relativeTo: .headline) }
    /// Body text. Inter 16.
    static var mfBody: Font { MeetfulFonts.text(size: 16, relativeTo: .body) }
    /// Slightly smaller body text, for rows under a heading. Inter 15.
    static var mfCallout: Font { MeetfulFonts.text(size: 15, relativeTo: .callout) }
    /// Labels and secondary lines. Inter 14.
    static var mfSubheadline: Font { MeetfulFonts.text(size: 14, relativeTo: .subheadline) }
    /// Notes and captions. Inter 13.
    static var mfFootnote: Font { MeetfulFonts.text(size: 13, relativeTo: .footnote) }
    /// The smallest text, never under 12. Inter 12.
    static var mfCaption: Font { MeetfulFonts.text(size: 12, relativeTo: .caption) }
}

enum MeetfulFonts {
    private static let displayFamily = "Bricolage Grotesque"
    private static let textFamily = "Inter"

    /// Registers the bundled fonts with this process once, the first time any Meetful font is used.
    private static let registration: Void = {
        for name in ["Inter", "BricolageGrotesque"] {
            guard let url = Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") else {
                assertionFailure("Missing bundled font \(name).ttf")
                continue
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error),
               let error = error?.takeRetainedValue(),
               CFErrorGetCode(error) != CTFontManagerError.alreadyRegistered.rawValue {
                assertionFailure("Couldn't register \(name).ttf: \(error)")
            }
        }
    }()

    private static func register() {
        _ = registration
    }

    static func display(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) -> Font {
        register()
        return .custom(displayFamily, size: size, relativeTo: style).weight(weight)
    }

    static func text(size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        register()
        return .custom(textFamily, size: size, relativeTo: style)
    }

    /// Navigation titles in Bricolage Grotesque. The bar itself stays the system's.
    ///
    /// The fonts are sized for the text size at launch: UIKit appearance fonts don't rescale, so
    /// a text-size change made while the app runs reaches the titles at the next launch.
    @MainActor
    static func applyNavigationBarAppearance() {
        let appearance = UINavigationBar.appearance()
        appearance.largeTitleTextAttributes = [
            .font: uiFont(family: displayFamily, size: 32, weight: .heavy, style: .largeTitle)
        ]
        appearance.titleTextAttributes = [
            .font: uiFont(family: displayFamily, size: 17, weight: .bold, style: .headline)
        ]
    }

    /// A UIKit font at one weight of a bundled variable font, scaled for the reader's text size.
    private static func uiFont(family: String, size: CGFloat, weight: UIFont.Weight, style: UIFont.TextStyle) -> UIFont {
        register()
        let descriptor = UIFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [UIFontDescriptor.TraitKey.weight: weight]
        ])
        return UIFontMetrics(forTextStyle: style).scaledFont(for: UIFont(descriptor: descriptor, size: size))
    }
}

extension View {
    /// The bordered prominent style with its label in on-pine, readable on the pine tint in light
    /// and dark. A disabled button keeps a muted label on the system's gray fill.
    func meetfulProminentButton() -> some View {
        buttonStyle(.borderedProminent).modifier(OnPineLabel())
    }

    /// Paper behind this screen and its lists and forms, in place of the system's white and
    /// grouped gray. Apply it to each screen's root inside its navigation stack.
    func meetfulBackground() -> some View {
        scrollContentBackground(.hidden)
            .containerBackground(Color.mfPaper, for: .navigation)
            .background(Color.mfPaper)
    }
}

private struct OnPineLabel: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.foregroundStyle(isEnabled ? Color.mfOnPine : Color.mfMuted)
    }
}
