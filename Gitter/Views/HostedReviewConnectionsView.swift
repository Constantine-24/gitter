import AppKit
import SwiftUI

extension AppModel {
    static let hostedConnections = HostedConnectionStore(
        defaults: UserDefaults.standard, credentials: HostedKeychainCredentialStore())
    static let hostedReviewServices = HostedReviewServices.live(connections: hostedConnections)
}

enum HostedConnectionSetupWording {
    static let welcomeTitle = "Open a Git repository"
    static let openRepository = "Open Repository…"
    static let openConnections = "Review Connections…"
    static let introduction = "Connect your account before opening a repository, or come back anytime."
    static let addConnection = "Add Connection…"
    static let addTitle = "Add a connection"
    static let back = "Back"
    static let tokenStorage = "Gitter stores the token in Keychain."
    static let saveFailed = "Gitter could not save the token in Keychain. Try connecting again."

    static func accountTitle(_ connection: HostedConnection) -> String {
        "\(HostedReviewWording.providerName(connection.provider)) · \(connection.identity.username)"
    }

    static func error(_ error: Error) -> String {
        switch error as? HostedReviewError {
        case .transport: "Gitter could not reach the provider. Check the address and try again."
        case .credentials: "Gitter could not use this token. Check the token and its permissions."
        default:
            if (error as? HostedHTTPError)?.status == 401 {
                Self.error(HostedReviewError.credentials)
            } else {
                HostedReviewWording.error(error)
            }
        }
    }
}

@MainActor @Observable
final class HostedConnectionSetup {
    private(set) var isAdding = false
    private(set) var problem: String?
    private var attempt: UUID?

    var provider: HostedProvider = .gitHub {
        didSet { if provider != oldValue { clearScope() } }
    }
    var address = HostedRemote.gitLabBase.absoluteString {
        didSet { if address != oldValue { clearScope() } }
    }
    var token = "" {
        didSet { if token != oldValue { problem = nil } }
    }

    func startAdding() {
        clearScope()
        provider = .gitHub
        address = HostedRemote.gitLabBase.absoluteString
        isAdding = true
    }

    func cancelAdding() {
        clearScope()
        isAdding = false
    }

    private func clearScope() {
        attempt = nil
        token = ""
        problem = nil
    }

    func connect(
        to connections: HostedConnectionStore, isProviderWriting: () -> Bool,
        verify: (HostedProvider, URL, String) async throws -> HostedIdentity
    ) async -> Bool {
        guard isAdding, attempt == nil, !token.isEmpty, !Task.isCancelled else { return false }
        guard !isProviderWriting() else {
            problem = HostedReviewWording.connectionBusy
            return false
        }
        let submittedProvider = provider
        let input = submittedProvider == .gitHub ? HostedRemote.gitHubBase.absoluteString : address
        guard let endpoint = HostedRemote.baseURL(for: submittedProvider, input: input) else {
            problem = HostedReviewWording.error(HostedReviewError.invalidEndpoint)
            return false
        }

        let submittedToken = token
        let submittedAttempt = UUID()
        attempt = submittedAttempt
        problem = nil
        defer { if attempt == submittedAttempt { attempt = nil } }

        let identity: HostedIdentity
        do {
            identity = try await verify(submittedProvider, endpoint, submittedToken)
        } catch {
            if attempt == submittedAttempt, !Task.isCancelled {
                problem = HostedConnectionSetupWording.error(error)
            }
            return false
        }
        guard attempt == submittedAttempt, token == submittedToken, !Task.isCancelled else { return false }
        guard !isProviderWriting() else {
            problem = HostedReviewWording.connectionBusy
            return false
        }
        let connection = HostedConnection(provider: submittedProvider, baseURL: endpoint, identity: identity)
        do {
            try connections.save(connection, token: submittedToken)
        } catch {
            problem = HostedConnectionSetupWording.saveFailed
            return false
        }
        cancelAdding()
        return true
    }
}

struct HostedReviewConnectionsView: View {
    let connections: HostedConnectionStore

    @State private var setup = HostedConnectionSetup()
    @State private var connectionTask: Task<Void, Never>?
    @State private var removal: HostedConnection?
    @State private var removalProblem: String?
    @State private var windowID: ObjectIdentifier?
    @FocusState private var tokenFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if setup.isAdding {
                addForm
            } else {
                accountList
            }
        }
        .padding(24)
        .frame(width: 500)
        .navigationTitle(HostedReviewWording.connections)
        .background {
            WindowAccessor { window in
                let identifier = ObjectIdentifier(window)
                Task { windowID = identifier }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if let window = notification.object as? NSWindow, ObjectIdentifier(window) == windowID {
                closeSetup()
            }
        }
        .onDisappear(perform: closeSetup)
        .alert(HostedReviewWording.disconnectPrompt, isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { connection in
            Button(HostedReviewWording.disconnect, role: .destructive) { remove(connection) }
            Button(HostedReviewWording.cancel, role: .cancel) {}
        } message: { connection in
            Text(verbatim: HostedReviewWording.accountLabel(connection))
            Text(HostedReviewWording.disconnectExplanation)
        }
    }

    private var accountList: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(HostedReviewWording.connections)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            if connections.connections.isEmpty {
                Text(HostedConnectionSetupWording.introduction)
                    .foregroundStyle(.secondary)
                Text(HostedReviewWording.noSavedConnections)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(.quaternary, in: .rect(cornerRadius: 8))
            } else {
                ViewThatFits(in: .vertical) {
                    accounts.fixedSize(horizontal: false, vertical: true)
                    ScrollView { accounts }
                }
                .frame(maxHeight: 196)
                .background(.quaternary, in: .rect(cornerRadius: 8))
            }

            if let removalProblem {
                Text(verbatim: removalProblem).foregroundStyle(.red)
            }

            HStack {
                Button(HostedConnectionSetupWording.addConnection) {
                    removalProblem = nil
                    setup.startAdding()
                }
                .disabled(providerWriteRunning)

                Spacer()

                if !connections.connections.isEmpty, !AppModel.windows.liveStores.contains(where: { $0.root != nil }) {
                    Button(HostedConnectionSetupWording.openRepository, action: openRepository)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var accounts: some View {
        VStack(spacing: 0) {
            ForEach(connections.connections, id: \.self) { connection in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: HostedConnectionSetupWording.accountTitle(connection))
                            .fontWeight(.medium)
                        Text(verbatim: connection.baseURL.absoluteString)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .truncationMode(.middle)
                    }
                    .lineLimit(1)
                    .help(HostedReviewWording.accountLabel(connection))
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button(HostedReviewWording.disconnect, role: .destructive) { removal = connection }
                        .fixedSize()
                        .disabled(providerWriteRunning)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                if connection != connections.connections.last { Divider() }
            }
        }
    }

    private var addForm: some View {
        @Bindable var setup = setup
        return VStack(alignment: .leading, spacing: 14) {
            Text(HostedConnectionSetupWording.addTitle)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    fieldTitle(HostedReviewWording.provider)
                    Picker(HostedReviewWording.provider, selection: $setup.provider) {
                        ForEach([HostedProvider.gitHub, .gitLab], id: \.self) { provider in
                            Text(HostedReviewWording.providerName(provider)).tag(provider)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                if setup.provider == .gitLab {
                    VStack(alignment: .leading, spacing: 5) {
                        fieldTitle(HostedReviewWording.gitLabAddress)
                        TextField(HostedReviewWording.gitLabAddress, text: $setup.address)
                            .labelsHidden()
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    fieldTitle(HostedReviewWording.token)
                    SecureField(HostedReviewWording.token, text: $setup.token)
                        .labelsHidden()
                        .focused($tokenFocused)
                    Group {
                        Text(setup.provider == .gitHub ? HostedReviewWording.githubTokenHelp : HostedReviewWording.gitlabTokenHelp)
                        Text(HostedConnectionSetupWording.tokenStorage)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
            .textFieldStyle(.roundedBorder)
            .disabled(connectionTask != nil)

            if let problem = setup.problem {
                Text(verbatim: problem).foregroundStyle(.red)
            }

            HStack {
                Button(HostedConnectionSetupWording.back, action: cancelAdding)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if connectionTask != nil { ProgressView().controlSize(.small) }
                Button(HostedReviewWording.connect, action: connect)
                    .keyboardShortcut(.defaultAction)
                    .disabled(setup.token.isEmpty || connectionTask != nil || providerWriteRunning)
            }
        }
        .defaultFocus($tokenFocused, true)
    }

    private func fieldTitle(_ title: String) -> some View {
        Text(title)
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
            .accessibilityHidden(true)
    }

    private var providerWriteRunning: Bool {
        AppModel.windows.liveStores.contains { $0.hostedReview?.isWriting == true }
    }

    private func connect() {
        guard !TestHost.isRunningTests, connectionTask == nil else { return }
        connectionTask = Task {
            let connected = await setup.connect(to: connections, isProviderWriting: { providerWriteRunning }) {
                provider, baseURL, token in
                let client = try HostedReviewServices.liveClient(provider: provider, baseURL: baseURL, token: token)
                return try await client.identity()
            }
            if connected { notifyWindows() }
            if !Task.isCancelled { connectionTask = nil }
        }
    }

    private func cancelAdding() {
        connectionTask?.cancel()
        connectionTask = nil
        setup.cancelAdding()
    }

    private func closeSetup() {
        cancelAdding()
        removal = nil
        removalProblem = nil
    }

    private func openRepository() {
        let windows = AppModel.windows
        let front = windows.store(of: NSApp.mainWindow) ?? windows.liveStores.last
        if case let .useFront(store) = RepositoryOpener.run(front: front) {
            windows.show(store)
        }
    }

    private func remove(_ connection: HostedConnection) {
        guard !TestHost.isRunningTests, !providerWriteRunning else {
            removalProblem = HostedReviewWording.connectionBusy
            return
        }
        do {
            try connections.remove(connection)
            removalProblem = nil
            notifyWindows()
        } catch {
            removalProblem = HostedReviewWording.error(error)
        }
    }

    private func notifyWindows() {
        for store in AppModel.windows.liveStores { store.hostedReview?.connectionsChanged() }
    }
}
