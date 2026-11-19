import SwiftUI

/// First run: the app needs the address of the viewer on the user's Mac. That
/// is the whole setup; Tailscale already decides who may reach it.
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var connecting = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connect to your Mac")
                            .font(.ui(.largeTitle).bold())
                        Text("The app opens the same viewer you use in the browser, over Tailscale. Nothing goes through a server.")
                            .font(.ui(.body))
                            .foregroundStyle(Theme.secondaryText)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Address")
                            .font(.ui(.footnote).weight(.semibold))
                            .textCase(.uppercase)
                            .foregroundStyle(Theme.tertiaryText)
                            .padding(.leading, 4)
                        TextField("your-mac.your-tailnet.ts.net", text: $address)
                            .textContentType(.URL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .focused($focused)
                            .onSubmit(connect)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 52)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(error == nil ? Theme.control : Color.red, lineWidth: error == nil ? 1.5 : 2)
                            )
                            .accessibilityLabel("Your Mac's address")
                        Text("The address you open the viewer at in a browser.")
                            .font(.ui(.footnote))
                            .foregroundStyle(Theme.tertiaryText)
                            .padding(.leading, 4)
                    }

                    if let error {
                        Label {
                            Text(error)
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.badText)
                        }
                        .font(.ui(.subheadline))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(Color(.systemGroupedBackground))
            .safeAreaInset(edge: .bottom) {
                Button(action: connect) {
                    HStack(spacing: 8) {
                        if connecting { ProgressView().tint(.white) }
                        Text(connecting ? "Connecting…" : "Connect")
                    }
                    .font(.ui(.headline))
                    .frame(maxWidth: 560, minHeight: 52)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || connecting)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
        .onAppear { focused = true }
    }

    private func connect() {
        guard !connecting else { return }
        connecting = true
        error = nil
        Task {
            do {
                try await model.connect(to: address)
            } catch {
                self.error = error.localizedDescription
            }
            connecting = false
        }
    }
}
