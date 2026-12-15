import SwiftUI

struct MagicLinkSentView: View {
    let email: String
    let onChangeEmail: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "envelope.badge")
                .font(.system(size: 56))
                .foregroundStyle(.tint)

            Text("Check your email")
                .font(.mfTitle)
                .fontWeight(.bold)

            Text("We've sent a sign-in link to **\(email)**")
                .foregroundStyle(Color.mfMuted)
                .multilineTextAlignment(.center)

            Spacer()

            Button("Change Email", action: onChangeEmail)
                .padding(.bottom)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .meetfulBackground()
        .navigationBarBackButtonHidden()
    }
}

#Preview {
    NavigationStack {
        MagicLinkSentView(email: "jake@example.com") {}
    }
}
