import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var isChecking = false
    @State private var confirmingSignOut = false

    var body: some View {
        @Bindable var settings = model.settings
        let connection = model.connection
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(connection.configuration.addresses.enumerated()), id: \.element.id) { index, address in
                        AddressStatusRow(
                            address: address,
                            role: index == 0 ? "Primary" : "Backup",
                            status: connection.addressStatuses[address.id],
                            isActive: connection.activeAddress?.id == address.id
                        )
                    }
                    Button {
                        Task {
                            isChecking = true
                            await connection.checkAllAddresses()
                            isChecking = false
                        }
                    } label: {
                        HStack {
                            Text("Check Connection")
                            Spacer()
                            if isChecking { ProgressView() }
                        }
                    }
                    .disabled(isChecking)
                    NavigationLink("Edit Addresses") {
                        ServerAddressesEditor()
                    }
                } header: {
                    Text("Server")
                } footer: {
                    Text(connectionSummary)
                        .accessibilityIdentifier("settings.connectionSummary")
                }

                Section {
                    Picker("Skip Back", selection: $settings.skipBackwardInterval) {
                        ForEach(AppSettings.skipIntervals, id: \.self) { seconds in
                            Text("\(Int(seconds)) seconds").tag(seconds)
                        }
                    }
                    Picker("Skip Forward", selection: $settings.skipForwardInterval) {
                        ForEach(AppSettings.skipIntervals, id: \.self) { seconds in
                            Text("\(Int(seconds)) seconds").tag(seconds)
                        }
                    }
                    Picker("Playback Speed", selection: Binding(
                        get: { model.player.rate },
                        set: { model.player.setRate($0) }
                    )) {
                        ForEach(AppSettings.playbackRates, id: \.self) { rate in
                            Text(TimeFormat.rate(rate)).tag(rate)
                        }
                    }
                    Toggle("Smart Rewind", isOn: $settings.smartRewind)
                    Toggle("Chapter Progress on Lock Screen", isOn: $settings.lockScreenUsesChapterProgress)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Smart Rewind replays a few seconds when you resume after a pause, more the longer you've been away.")
                }

                Section("Downloads") {
                    Toggle("Download over Cellular", isOn: $settings.allowCellularDownloads)
                    LabeledContent("Storage Used", value: TimeFormat.bytes(model.downloads.totalBytes))
                    if !model.syncQueue.isEmpty {
                        LabeledContent("Waiting to Sync", value: "\(model.syncQueue.operations.count)")
                    }
                }

                Section("Account") {
                    LabeledContent("Signed In As", value: model.user?.username ?? "—")
                    LabeledContent("Server Version", value: connection.serverVersion ?? "—")
                    Button("Sign Out", role: .destructive) {
                        confirmingSignOut = true
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: DeviceIdentity.appVersion)
                    Button("Clear Image Cache") {
                        model.images.clearDiskCache()
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: settings.skipForwardInterval) { model.player.settingsChanged() }
            .onChange(of: settings.skipBackwardInterval) { model.player.settingsChanged() }
            .onChange(of: settings.lockScreenUsesChapterProgress) { model.player.settingsChanged() }
            .confirmationDialog("Sign out of Audiobookshelf?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) {
                    Task {
                        dismiss()
                        await model.signOut()
                    }
                }
            } message: {
                Text("Downloaded books stay on this iPhone.")
            }
        }
    }

    private var connectionSummary: String {
        let connection = model.connection
        switch connection.state {
        case .connected(let address):
            let via = "Connected via \(address.label)"
            return connection.isUsingBackup
                ? "\(via). The primary address will be used again as soon as it's reachable."
                : via + "."
        case .resolving:
            return "Connecting…"
        case .offline:
            return "Can't reach the server on any address. Downloaded books still play."
        case .idle:
            return "No server configured."
        }
    }
}
