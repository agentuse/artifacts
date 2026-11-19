import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            List {
                Section("Your Mac") {
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer")
                            .font(.ui(.title3))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 40, height: 40)
                            .background(Theme.answeredBackground, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.client?.hostLabel.split(separator: ".").first.map(String.init) ?? "Not connected")
                                .font(.ui(.headline))
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(model.error == nil ? Color.green : Color.orange)
                                    .frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                Text(model.error == nil ? "Connected over Tailscale" : "Can't reach it right now")
                                    .font(.ui(.footnote))
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    if let host = model.client?.hostLabel {
                        LabeledContent("Address", value: host)
                            .font(.ui(.subheadline))
                    }
                }
                Section {
                    LabeledContent("Notifications", value: notificationStatus)
                    if notificationsDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Turn on in Settings", destination: url)
                    }
                } header: {
                    Text("Notify me")
                } footer: {
                    Text(notificationFooter)
                }
                // The Mac has no alternate app icons; the Dock shows the app's own.
                if !Platform.isMac {
                    Section("App icon") {
                        AppIconPicker()
                    }
                }
                Section {
                    Button("Forget this Mac", role: .destructive) { confirmForget = true }
                } footer: {
                    Text("Takes you back to the connect screen. Who can reach your Mac is up to Tailscale, as in the browser.")
                }
            }
            .listStyle(.insetGrouped)
            .macReadableWidth()
            .navigationTitle("Settings")
            .macHidesNavigationBar()
            .confirmationDialog("Forget this Mac?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { Task { await model.forget() } }
            } message: {
                Text("You can connect again with its address.")
            }
            .task { authorization = await PushPermission.status() }
        }
    }

    @State private var authorization: UNAuthorizationStatus = .notDetermined

    private var notificationsDenied: Bool { authorization == .denied }

    private var notificationStatus: String {
        switch authorization {
        case .denied: return "Off"
        case .notDetermined: return "Not asked yet"
        default:
            if model.pushError != nil { return "Not registered" }
            if model.pushConfigured == false { return "Mac has no push key" }
            return model.pushToken == nil ? "Registering…" : "On"
        }
    }

    private var notificationFooter: String {
        if let error = model.pushError { return error }
        return "Decide, test and access arrive as time-sensitive alerts; failures as normal ones. Done and FYI stay quiet in the Inbox."
    }
}
