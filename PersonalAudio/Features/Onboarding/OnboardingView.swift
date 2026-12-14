import SwiftUI

struct OnboardingView: View {
    private enum Field: Hashable {
        case primary, backup, username, password
    }

    @Environment(AppModel.self) private var model
    @State private var primaryText = ""
    @State private var backupText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var primaryStatus: AddressStatus?
    @State private var backupStatus: AddressStatus?
    @State private var isTesting = false
    @State private var isSigningIn = false
    @State private var errorMessage: String?
    @FocusState private var focus: Field?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    header
                        .listRowBackground(Color.clear)
                }

                Section {
                    AddressField(title: "Server Address", placeholder: "https://abs.example.com", text: $primaryText, status: primaryStatus, identifier: "onboarding.primary")
                        .focused($focus, equals: .primary)
                        .onSubmit { focus = .backup }
                } header: {
                    Text("Server")
                } footer: {
                    Text("The address you normally use, such as your domain or home network IP.")
                }

                Section {
                    AddressField(title: "Backup Address", placeholder: "http://100.x.y.z:13378", text: $backupText, status: backupStatus, identifier: "onboarding.backup")
                        .focused($focus, equals: .backup)
                        .onSubmit { focus = .username }
                } header: {
                    Text("Backup Address (Optional)")
                } footer: {
                    Text("Tried automatically whenever the server address can't be reached, for example your Tailscale IP or MagicDNS name.")
                }

                Section("Account") {
                    TextField("Username", text: $username)
                        .accessibilityIdentifier("onboarding.username")
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Password", text: $password)
                        .accessibilityIdentifier("onboarding.password")
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { Task { await signIn() } }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Label("Test Connection", systemImage: "antenna.radiowaves.left.and.right")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                    }
                    .disabled(URLNormalizer.normalize(primaryText) == nil || isTesting)
                }

                Section {
                    Button {
                        Task { await signIn() }
                    } label: {
                        Group {
                            if isSigningIn {
                                ProgressView()
                            } else {
                                Text("Sign In").fontWeight(.semibold)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!canSignIn || isSigningIn)
                    .accessibilityIdentifier("onboarding.signIn")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear(perform: prefill)
            .onChange(of: primaryText) { primaryStatus = nil }
            .onChange(of: backupText) { backupStatus = nil }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "headphones")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 84, height: 84)
                .background(
                    LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .shadow(color: .orange.opacity(0.35), radius: 12, y: 6)
                .accessibilityHidden(true)
            Text("PersonalAudio")
                .font(.largeTitle.weight(.bold))
            Text("Sign in to your Audiobookshelf server")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    private var canSignIn: Bool {
        URLNormalizer.normalize(primaryText) != nil && !username.isEmpty
    }

    private func prefill() {
        let configuration = model.connection.configuration
        if primaryText.isEmpty, let primary = configuration.primary {
            primaryText = primary.url.absoluteString
        }
        if backupText.isEmpty, let backup = configuration.backup {
            backupText = backup.url.absoluteString
        }
        if username.isEmpty, let cachedUser = model.user {
            username = cachedUser.username
        }
        if let message = model.errorMessage {
            errorMessage = message
            model.errorMessage = nil
        }
    }

    private func addresses() -> (ServerAddress, ServerAddress?)? {
        guard let primaryURL = URLNormalizer.normalize(primaryText) else {
            errorMessage = "Enter a valid server address."
            return nil
        }
        let primary = ServerAddress(url: primaryURL, label: AddressLabeler.suggestedLabel(for: primaryURL, isPrimary: true))
        let trimmed = backupText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (primary, nil) }
        guard let backupURL = URLNormalizer.normalize(trimmed) else {
            errorMessage = "The backup address isn't a valid URL."
            return nil
        }
        guard backupURL != primaryURL else { return (primary, nil) }
        return (primary, ServerAddress(url: backupURL, label: AddressLabeler.suggestedLabel(for: backupURL, isPrimary: false)))
    }

    private func testConnection() async {
        guard let pair = addresses() else { return }
        let (primary, backup) = pair
        errorMessage = nil
        isTesting = true
        defer { isTesting = false }
        primaryStatus = .checking
        backupStatus = backup == nil ? nil : .checking
        async let primaryResult = HTTPServerProbe().probe(primary.url)
        if let backup {
            async let backupResult = HTTPServerProbe().probe(backup.url)
            let (first, second) = await (primaryResult, backupResult)
            primaryStatus = AddressStatus(first)
            backupStatus = AddressStatus(second)
        } else {
            primaryStatus = AddressStatus(await primaryResult)
        }
    }

    private func signIn() async {
        guard canSignIn, !isSigningIn, let pair = addresses() else { return }
        let (primary, backup) = pair
        focus = nil
        errorMessage = nil
        isSigningIn = true
        defer { isSigningIn = false }
        do {
            try await model.signIn(primary: primary, backup: backup, username: username, password: password)
            password = ""
        } catch ABSError.offline {
            primaryStatus = model.connection.addressStatuses[primary.id]
            if let backup {
                backupStatus = model.connection.addressStatuses[backup.id]
            }
            errorMessage = backup == nil
                ? "Couldn't reach your server. Check the address, or add a backup address."
                : "Couldn't reach your server at either address."
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
