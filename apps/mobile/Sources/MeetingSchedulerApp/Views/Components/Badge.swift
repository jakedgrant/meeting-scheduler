//
//  Badge.swift
//  MeetingScheduler
//
//  Created by Jake Grant on 3/2/26.
//

import SwiftUI
import Shared

/// A pill label: `foreground` text on a `background` fill.
struct Badge: View {
    let title: String
    let foreground: Color
    let background: Color

    var body: some View {
        Text(title)
            .font(.mfCaption)
            .fontWeight(.semibold)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(background)
            .foregroundStyle(foreground)
            .clipShape(Capsule())
    }
}

// MARK: - StatusBadge

struct StatusBadge: View {
    let status: PollStatus

    var body: some View {
        switch status {
        case .active: Badge(title: title, foreground: .mfPine, background: .mfPineTint)
        case .closed: Badge(title: title, foreground: .mfInk, background: .mfWarnBg)
        case .draft, .archived: Badge(title: title, foreground: .mfMuted, background: .mfSunken)
        }
    }

    private var title: String { status.rawValue.capitalized }
}

// MARK: - OwnerBadge

struct OwnerBadge: View {
    var body: some View {
        Badge(title: "Owner", foreground: .mfOnPine, background: .mfPine)
    }
}

// MARK: - Previews

#Preview("Badge Variants") {
    VStack(spacing: 12) {
        OwnerBadge()
        StatusBadge(status: .draft)
        StatusBadge(status: .active)
        StatusBadge(status: .closed)
        StatusBadge(status: .archived)
    }
    .padding()
}
