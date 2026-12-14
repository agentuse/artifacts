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
                            .font(.serif(.largeTitle))
                            .foregroundStyle(Studio.ink)
                        Text("The app opens the same viewer you use in the browser, over Tailscale. Nothing goes through a server.")
                            .font(.ui(.body))
                            .foregroundStyle(Studio.slate)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Address")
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
                            .background(Studio.surface, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14)
                                    .strokeBorder(error == nil ? Studio.control : Studio.bad, lineWidth: error == nil ? 1 : 2)
                            )
                            .accessibilityLabel("Your Mac's address")
                        Text("The address you open the viewer at in a browser.")
                            .font(.ui(.footnote))
                            .foregroundStyle(Studio.mute)
                            .padding(.leading, 4)
                    }

                    if let error {
                        Label {
                            Text(error)
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Studio.bad)
                        }
                        .font(.ui(.subheadline))
                        .foregroundStyle(Studio.ink)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Studio.badBg, in: RoundedRectangle(cornerRadius: Studio.radius))
                    }
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(Studio.ground)
            .safeAreaInset(edge: .bottom) {
                Button(action: connect) {
                    HStack(spacing: 8) {
                        if connecting { ProgressView().tint(Studio.onFill) }
                        Text(connecting ? "Connecting…" : "Connect")
                    }
                    .font(.ui(.headline))
                    .frame(maxWidth: 560, minHeight: 52)
                    .foregroundStyle(Studio.onFill)
                    .background(Studio.fill, in: Capsule())
                    .opacity(address.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || connecting)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
        }
        .onAppear { focused = true }
        .reloadCommand(enabled: !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !connecting) {
            if !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { await tryConnection() }
        }
    }

    private func connect() {
        Task { await tryConnection() }
    }

    private func tryConnection() async {
        guard !connecting else { return }
        connecting = true
        error = nil
        do {
            try await model.connect(to: address)
        } catch {
            self.error = error.localizedDescription
        }
        connecting = false
    }
}
