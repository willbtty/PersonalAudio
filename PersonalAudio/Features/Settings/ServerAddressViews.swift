import SwiftUI

/// URL text field with a live reachability indicator.
struct AddressField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var status: AddressStatus?
    var identifier: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(title, text: $text, prompt: Text(placeholder))
                    .accessibilityIdentifier(identifier ?? title)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                StatusIcon(status: status)
            }
            if let detail = status?.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct StatusIcon: View {
    var status: AddressStatus?

    var body: some View {
        switch status {
        case .checking:
            ProgressView()
        case .reachable:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("Reachable")
        case .unreachable:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityLabel("Unreachable")
        case .unknown, nil:
            EmptyView()
        }
    }
}

extension AddressStatus {
    var detail: String? {
        switch self {
        case .reachable(let version): version.map { "Audiobookshelf \($0)" } ?? "Reachable"
        case .unreachable(let reason): reason
        case .checking: "Checking…"
        case .unknown: nil
        }
    }
}

/// One configured address in Settings, with its live status.
struct AddressStatusRow: View {
    let address: ServerAddress
    let role: String
    let status: AddressStatus?
    let isActive: Bool

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(dotColor)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(address.label).font(.body.weight(.medium))
                    Text(role)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: .capsule)
                    if isActive {
                        Text("In Use")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.green, in: .capsule)
                    }
                }
                Text(URLNormalizer.displayString(for: address.url))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = status?.detail, status != .checking {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if status == .checking {
                ProgressView()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var dotColor: Color {
        switch status {
        case .reachable: .green
        case .unreachable: .red
        case .checking: .yellow
        case .unknown, nil: isActive ? .green : .gray
        }
    }
}

/// Edit the primary and backup addresses after sign-in.
struct ServerAddressesEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var primaryText = ""
    @State private var primaryLabel = ""
    @State private var backupText = ""
    @State private var backupLabel = ""
    @State private var errorMessage: String?
    @State private var statuses: [Int: AddressStatus] = [:]

    var body: some View {
        Form {
            Section {
                AddressField(title: "Address", placeholder: "https://abs.example.com", text: $primaryText, status: statuses[0])
                TextField("Name (optional)", text: $primaryLabel)
            } header: {
                Text("Primary")
            } footer: {
                Text("Always preferred when it can be reached.")
            }

            Section {
                AddressField(title: "Address", placeholder: "http://100.x.y.z:13378", text: $backupText, status: statuses[1])
                TextField("Name (optional)", text: $backupLabel)
            } header: {
                Text("Backup")
            } footer: {
                Text("Used automatically when the primary address doesn't answer, e.g. your Tailscale IP or MagicDNS name. Both addresses must reach the same Audiobookshelf server.")
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button("Test Addresses") {
                    Task { await test() }
                }
            }
        }
        .navigationTitle("Server Addresses")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(URLNormalizer.normalize(primaryText) == nil)
            }
        }
        .onAppear(perform: prefill)
    }

    private func prefill() {
        let configuration = model.connection.configuration
        if let primary = configuration.primary {
            primaryText = primary.url.absoluteString
            primaryLabel = primary.label
        }
        if let backup = configuration.backup {
            backupText = backup.url.absoluteString
            backupLabel = backup.label
        }
    }

    private func buildAddresses() -> [ServerAddress]? {
        guard let primaryURL = URLNormalizer.normalize(primaryText) else {
            errorMessage = "Enter a valid primary address."
            return nil
        }
        let existing = model.connection.configuration
        let primaryName = primaryLabel.trimmingCharacters(in: .whitespaces)
        var addresses = [ServerAddress(
            id: existing.primary?.id ?? UUID(),
            url: primaryURL,
            label: primaryName.isEmpty ? AddressLabeler.suggestedLabel(for: primaryURL, isPrimary: true) : primaryName
        )]
        let backupTrimmed = backupText.trimmingCharacters(in: .whitespaces)
        if !backupTrimmed.isEmpty {
            guard let backupURL = URLNormalizer.normalize(backupTrimmed) else {
                errorMessage = "The backup address isn't a valid URL."
                return nil
            }
            if backupURL != primaryURL {
                let backupName = backupLabel.trimmingCharacters(in: .whitespaces)
                addresses.append(ServerAddress(
                    id: existing.backup?.id ?? UUID(),
                    url: backupURL,
                    label: backupName.isEmpty ? AddressLabeler.suggestedLabel(for: backupURL, isPrimary: false) : backupName
                ))
            }
        }
        errorMessage = nil
        return addresses
    }

    private func test() async {
        guard let addresses = buildAddresses() else { return }
        for index in addresses.indices { statuses[index] = .checking }
        await withTaskGroup(of: (Int, ProbeResult).self) { group in
            for (index, address) in addresses.enumerated() {
                let url = address.url
                group.addTask { (index, await HTTPServerProbe().probe(url)) }
            }
            for await (index, result) in group {
                statuses[index] = AddressStatus(result)
            }
        }
    }

    private func save() {
        guard let addresses = buildAddresses() else { return }
        model.connection.configuration = ServerConfiguration(addresses: addresses)
        Task { await model.connection.checkAllAddresses() }
        dismiss()
    }
}
