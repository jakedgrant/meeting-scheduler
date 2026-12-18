//
//  MeetingSchedulerApp.swift
//  MeetingScheduler
//
//  Created by Jake Grant on 12/31/25.
//

import SwiftUI
import MeetingSchedulerApp
import Shared

@main
struct MeetingSchedulerAppMain: App {
    private let launch = Launch.current

    var body: some Scene {
        WindowGroup {
            switch launch {
            case .live(let services): MeetingSchedulerApp.AppRootView(services: services)
            #if DEBUG
            case .demo: MeetingSchedulerApp.DemoRootView()
            #endif
            }
        }
    }
}

/// Which services the app runs on. A debug build launched with `-demo` runs on sample polls and
/// never builds the live services, so it signs in to nothing and reaches no backend.
@MainActor
private enum Launch {
    case live(AppServices)
    #if DEBUG
    case demo
    #endif

    static var current: Launch {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { return .demo }
        #endif
        return .live(.live())
    }
}
