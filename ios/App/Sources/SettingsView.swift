import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer")
                            .font(.ui(.body))
                            .foregroundStyle(Studio.ink)
                            .frame(width: 44, height: 44)
                            .background(Studio.wash, in: RoundedRectangle(cornerRadius: 12))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.client?.hostLabel.split(separator: ".").first.map(String.init) ?? "Not connected")
                                .font(.ui(.headline))
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(model.error == nil ? Studio.green : Studio.wait)
                                    .frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                Text(model.error == nil ? "Connected over Tailscale" : "Can't reach it right now")
                                    .font(.ui(.footnote))
                                    .foregroundStyle(model.error == nil ? Studio.green : Studio.wait)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Studio.surface)
                    if let host = model.client?.hostLabel {
                        LabeledContent("Address", value: host)
                            .font(.ui(.subheadline))
                            .listRowBackground(Studio.surface)
                    }
                } header: {
                    SectionTitle("Your Mac").padding(.leading, -4)
                }
                Section {
                    LabeledContent("Notifications", value: notificationStatus).listRowBackground(Studio.surface)
                    if notificationsDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Turn on in Settings", destination: url).listRowBackground(Studio.surface)
                    }
                } header: {
                    SectionTitle("Notify me").padding(.leading, -4)
                } footer: {
                    Text(notificationFooter).foregroundStyle(Studio.mute)
                }
                // The Mac has no alternate app icons; the Dock shows the app's own.
                if !Platform.isMac {
                    Section {
                        AppIconPicker().listRowBackground(Studio.surface)
                    } header: {
                        SectionTitle("App icon").padding(.leading, -4)
                    }
                }
                Section {
                    LabeledContent("Build", value: buildLabel)
                        .font(.ui(.subheadline))
                        .listRowBackground(Studio.surface)
                } header: {
                    SectionTitle("This app").padding(.leading, -4)
                } footer: {
                    Text("The branch and commit this copy was built from.").foregroundStyle(Studio.mute)
                }
                Section {
                    Button("Forget this Mac", role: .destructive) { confirmForget = true }
                        .foregroundStyle(Studio.bad)
                        .listRowBackground(Studio.surface)
                } footer: {
                    Text("Takes you back to the connect screen. Who can reach your Mac is up to Tailscale, as in the browser.").foregroundStyle(Studio.mute)
                }
            }
            .listStyle(.insetGrouped)
            .studioList()
            .macReadableWidth()
            .navigationTitle("Settings")
            .macHidesNavigationBar()
            .confirmationDialog("Forget this Mac?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { Task { await model.forget() } }
            } message: {
                Text("You can connect again with its address.")
            }
            .reloadCommand {
                await model.refresh(force: true)
                authorization = await PushPermission.status()
            }
            .task { authorization = await PushPermission.status() }
        }
    }

    @State private var authorization: UNAuthorizationStatus = .notDetermined

    private var buildLabel: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let branch = info["ArtifactsBuildBranch"] as? String ?? "unknown branch"
        let commit = info["ArtifactsBuildCommit"] as? String ?? "unknown commit"
        return "\(version) · \(branch) · \(commit)"
    }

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
