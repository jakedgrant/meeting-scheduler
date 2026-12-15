import SwiftUI
import Shared
import RevenueCat

struct PaywallView: View {
    @Environment(\.authService) private var authService
    @Environment(\.dismiss) var dismiss
    @Environment(\.purchaseService) var purchaseService

    @State var selectedPackage: Package?
    @State var isPurchasing = false
    @State var errorMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    header
                    packagesSection
                    featuresSection
                    errorMessageView
                    purchaseButton
                    restoreButton
                    termsText
                }
                .padding(.bottom)
                .readableWidth()
            }
            .meetfulBackground()
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        dismiss()
                    }
                }
            }
            .task {
                await purchaseService.loadOfferings()
            }
        }
    }

    // MARK: - Subviews

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: "star.fill")
                .font(.system(size: 50))
                .foregroundStyle(Color.mfMarigold)

            Text("Upgrade to Pro")
                .font(.mfDisplay)
                .fontWeight(.bold)

            Text("Unlock unlimited polls and premium features")
                .foregroundStyle(Color.mfMuted)
                .multilineTextAlignment(.center)
        }
        .padding(.top)
    }

    @ViewBuilder
    private var packagesSection: some View {
        if let offering = purchaseService.currentOffering {
            VStack(spacing: 12) {
                ForEach(offering.availablePackages, id: \.identifier) { package in
                    PackageCard(
                        package: package,
                        isSelected: selectedPackage?.identifier == package.identifier,
                        action: { selectedPackage = package }
                    )
                }
            }
            .padding(.horizontal)
        } else if purchaseService.isLoading {
            ProgressView("Loading plans...")
                .padding()
        } else {
            Text("No plans available")
                .foregroundStyle(Color.mfMuted)
        }
    }

    private var featuresSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What you get:")
                .font(.mfHeading)

            FeatureRow(icon: "infinity", text: "Unlimited active polls")
            FeatureRow(icon: "person.3.fill", text: "Up to \(PollCreationEntitlement.pro.participantLimit) participants per poll")
            FeatureRow(icon: "calendar", text: "Calendar integrations")
            FeatureRow(icon: "bell.fill", text: "Priority notifications")
        }
        .padding()
        .background(Color.mfSunken)
        .clipShape(RoundedRectangle(cornerRadius: MeetfulRadius.card))
        .padding(.horizontal)
    }

    @ViewBuilder
    private var errorMessageView: some View {
        if let error = errorMessage {
            Text(error)
                .foregroundStyle(Color.mfDanger)
                .font(.mfCaption)
                .padding(.horizontal)
        }
    }

    private var purchaseButton: some View {
        Button(action: purchase) {
            HStack {
                if isPurchasing {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color.mfOnPine))
                }
                Text(isPurchasing ? "Processing..." : "Subscribe Now")
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(selectedPackage != nil ? Color.mfPine : Color.mfLine)
            .foregroundStyle(selectedPackage != nil ? Color.mfOnPine : Color.mfMuted)
            .clipShape(RoundedRectangle(cornerRadius: MeetfulRadius.button))
        }
        .disabled(selectedPackage == nil || isPurchasing)
        .padding(.horizontal)
    }

    private var restoreButton: some View {
        Button("Restore Purchases") {
            restorePurchases()
        }
        .font(.mfCaption)
        .foregroundStyle(Color.mfMuted)
    }

    private var termsText: some View {
        Text("Cancel anytime. By subscribing, you agree to our Terms of Service.")
            .font(.mfCaption)
            .foregroundStyle(.tertiary)
            .multilineTextAlignment(.center)
            .padding(.horizontal)
    }

    // MARK: - Actions

    private func purchase() {
        guard let package = selectedPackage else { return }
        isPurchasing = true
        errorMessage = nil
        authService.performSessionTask(
            operation: { _ in _ = try await purchaseService.purchase(package: package) },
            onSuccess: { _ in dismiss() },
            onFailure: { errorMessage = $0.localizedDescription },
            onCompletion: { isPurchasing = false }
        )
    }

    private func restorePurchases() {
        isPurchasing = true
        errorMessage = nil
        authService.performSessionTask(
            operation: { _ in _ = try await purchaseService.restorePurchases() },
            onSuccess: { _ in
                if purchaseService.hasProAccess {
                    dismiss()
                } else {
                    errorMessage = "No purchases to restore"
                }
            },
            onFailure: { errorMessage = $0.localizedDescription },
            onCompletion: { isPurchasing = false }
        )
    }

}

// MARK: - PackageCard

struct PackageCard: View {
    let package: Package
    let isSelected: Bool
    let action: () -> Void

    private var packageTitle: String {
        let id = package.identifier.lowercased()
        if id.contains("team") { return "Team" }
        if id.contains("pro") { return "Pro" }
        return package.identifier
    }

    private var packagePeriod: String {
        switch package.packageType {
        case .annual: return "Yearly"
        case .monthly: return "Monthly"
        default: return ""
        }
    }

    private var isAnnual: Bool {
        package.packageType == .annual
    }

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(packageTitle)
                        .font(.mfHeading)
                    Text(packagePeriod)
                        .font(.mfCaption)
                        .foregroundStyle(Color.mfMuted)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text(package.localizedPriceString)
                        .font(.mfHeading)
                        .fontWeight(.bold)
                        .foregroundStyle(Color.mfPine)

                    if isAnnual {
                        Text("Save 17%")
                            .font(.mfCaption)
                            .foregroundStyle(Color.mfPine)
                    }
                }
            }
            .padding()
            .background(isSelected ? Color.mfPineTint : Color.mfCard)
            .overlay(
                RoundedRectangle(cornerRadius: MeetfulRadius.card)
                    .strokeBorder(isSelected ? Color.mfPine : Color.mfLine, lineWidth: isSelected ? 2 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: MeetfulRadius.card))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - FeatureRow

struct FeatureRow: View {
    let icon: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(Color.mfPine)
                .frame(width: 24)

            Text(text)
                .font(.mfSubheadline)
        }
    }
}

#Preview("Free User") {
    PaywallView()
        .previewServices(purchases: MockPurchaseService.free)
}

#Preview("Pro User") {
    PaywallView()
        .previewServices(purchases: MockPurchaseService.pro)
}
