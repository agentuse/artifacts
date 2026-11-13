import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            List {
                Section("Your Mac") {
                    HStack(spacing: 14) {
                        Image(systemName: "desktopcomputer")
                            .font(.title3)
                            .foregroundStyle(Theme.accent)
                            .frame(width: 40, height: 40)
                            .background(Theme.answeredBackground, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.client?.hostLabel.split(separator: ".").first.map(String.init) ?? "Not connected")
                                .font(.headline)
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(model.error == nil ? Color.green : Color.orange)
                                    .frame(width: 8, height: 8)
                                    .accessibilityHidden(true)
                                Text(model.error == nil ? "Connected over Tailscale" : "Can't reach it right now")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    if let host = model.client?.hostLabel {
                        LabeledContent("Address", value: host)
                            .font(.subheadline)
                    }
                }
                Section {
                    Button("Forget this Mac", role: .destructive) { confirmForget = true }
                } footer: {
                    Text("Takes you back to the connect screen. Who can reach your Mac is up to Tailscale, as in the browser.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .confirmationDialog("Forget this Mac?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { model.forget() }
            } message: {
                Text("You can connect again with its address.")
            }
        }
    }
}
