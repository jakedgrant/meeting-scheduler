import SwiftUI
import Shared

/// The application's root. Requiring `services` makes it a compile error to launch
/// without them; everything below reads the same instances from the environment.
public struct AppRootView: View {
    private let services: AppServices
    /// A poll link waiting for the Meets tab. It is kept here, above sign-in, so a link opened
    /// while signed out opens once someone signs in.
    @State private var pendingPollLink: PollLink?

    public init(services: AppServices) {
        self.services = services
        MeetfulFonts.applyNavigationBarAppearance()
    }

    public var body: some View {
        ContentView(pendingPollLink: $pendingPollLink)
            .font(.mfBody)
            .tint(.mfPine)
            .appServices(services)
            .onOpenURL { url in
                if let link = PollLink(url: url) {
                    pendingPollLink = link
                } else {
                    // Auth callbacks; the service ignores any other URL.
                    Task { await services.handleDeepLink(url: url) }
                }
            }
    }
}

#if DEBUG
/// The app signed in to sample polls with no backend, for checking screens by hand. The app
/// shows it when a debug build launches with `-demo`.
public struct DemoRootView: View {
    private let clock = AppClock.system
    @State private var demo: DemoServices
    @State private var pendingPollLink: PollLink?

    public init() {
        _demo = State(initialValue: DemoServices(now: clock.now))
        MeetfulFonts.applyNavigationBarAppearance()
    }

    public var body: some View {
        ContentView(pendingPollLink: $pendingPollLink)
            .font(.mfBody)
            .tint(.mfPine)
            .previewServices(
                auth: demo.auth, polls: demo.polls, calendar: demo.calendar, purchases: demo.purchases, clock: clock)
    }
}
#endif
