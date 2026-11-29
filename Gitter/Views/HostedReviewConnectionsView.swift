import SwiftUI

extension AppModel {
    static let hostedConnections = HostedConnectionStore(
        defaults: UserDefaults.standard, credentials: HostedKeychainCredentialStore())
    static let hostedReviewServices = HostedReviewServices.live(connections: hostedConnections)
}

struct HostedReviewConnectionsView: View {
    let connections: HostedConnectionStore

    @State private var provider: HostedProvider = .gitHub
    @State private var address = HostedRemote.gitLabBase.absoluteString
    @State private var token = ""
    @State private var isConnecting = false
    @State private var problem: String?
    @State private var removal: HostedConnection?

    var body: some View {
        Form {
            Section(HostedReviewWording.connections) {
                if connections.connections.isEmpty {
                    Text(HostedReviewWording.noSavedConnections).foregroundStyle(.secondary)
                }
                ForEach(connections.connections, id: \.self) { connection in
                    HStack {
                        Text(verbatim: HostedReviewWording.accountLabel(connection))
                            .textSelection(.enabled)
                        Spacer()
                        Button(HostedReviewWording.disconnect, role: .destructive) { removal = connection }
                            .disabled(isConnecting || providerWriteRunning)
                    }
                }
            }
            Section {
                Picker(HostedReviewWording.provider, selection: $provider) {
                    ForEach([HostedProvider.gitHub, .gitLab], id: \.self) { provider in
                        Text(HostedReviewWording.providerName(provider)).tag(provider)
                    }
                }
                if provider == .gitLab {
                    TextField(HostedReviewWording.gitLabAddress, text: $address)
                }
                SecureField(HostedReviewWording.token, text: $token)
                Text(provider == .gitHub ? HostedReviewWording.githubTokenHelp : HostedReviewWording.gitlabTokenHelp)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                HStack {
                    Button(HostedReviewWording.connect) { Task { await connect() } }
                        .disabled(token.isEmpty || isConnecting || providerWriteRunning)
                    if isConnecting { ProgressView().controlSize(.small) }
                }
                if let problem {
                    Text(verbatim: problem).foregroundStyle(.red)
                }
            }
            .disabled(isConnecting)
        }
        .formStyle(.grouped)
        .navigationTitle(HostedReviewWording.connections)
        .frame(width: 610, height: 390)
        .alert(HostedReviewWording.disconnectPrompt, isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { connection in
            Button(HostedReviewWording.disconnect, role: .destructive) { remove(connection) }
            Button(HostedReviewWording.cancel, role: .cancel) {}
        } message: { connection in
            Text(verbatim: HostedReviewWording.accountLabel(connection))
            Text(HostedReviewWording.disconnectExplanation)
        }
        .onDisappear { token = "" }
        .onChange(of: provider) { token = ""; problem = nil }
        .onChange(of: address) { token = ""; problem = nil }
    }

    private var providerWriteRunning: Bool {
        AppModel.windows.liveStores.contains { $0.hostedReview?.isWriting == true }
    }

    private func connect() async {
        guard !TestHost.isRunningTests, !isConnecting, !providerWriteRunning else { return }
        let input = provider == .gitHub ? HostedRemote.gitHubBase.absoluteString : address
        guard let baseURL = HostedRemote.baseURL(for: provider, input: input) else {
            problem = HostedReviewWording.error(HostedReviewError.invalidEndpoint)
            return
        }
        let submittedProvider = provider
        let submittedToken = token
        isConnecting = true
        problem = nil
        defer { isConnecting = false }
        do {
            let client = try HostedReviewServices.liveClient(provider: submittedProvider, baseURL: baseURL, token: submittedToken)
            let identity = try await client.identity()
            guard token == submittedToken else { return }
            guard !providerWriteRunning else {
                problem = HostedReviewWording.connectionBusy
                return
            }
            try connections.save(HostedConnection(provider: submittedProvider, baseURL: baseURL, identity: identity), token: submittedToken)
            token = ""
            notifyWindows()
        } catch {
            problem = HostedReviewWording.error(error)
        }
    }

    private func remove(_ connection: HostedConnection) {
        guard !TestHost.isRunningTests, !providerWriteRunning else {
            problem = HostedReviewWording.connectionBusy
            return
        }
        do {
            try connections.remove(connection)
            problem = nil
            notifyWindows()
        } catch {
            problem = HostedReviewWording.error(error)
        }
    }

    private func notifyWindows() {
        for store in AppModel.windows.liveStores { store.hostedReview?.connectionsChanged() }
    }
}
