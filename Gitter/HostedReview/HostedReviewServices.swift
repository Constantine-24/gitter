import CryptoKit
import Foundation

/// One provider account's review for a request, shared by every Gitter window.
struct HostedDraftScope: Codable, Hashable {
    let project: HostedProject
    let accountID: String
    let number: Int

    init(project: HostedProject, accountID: String, number: Int) {
        self.project = HostedProject(provider: project.provider, baseURL: project.baseURL,
            path: project.provider == .gitHub ? project.path.lowercased() : project.path)
        self.accountID = accountID
        self.number = number
    }
}

struct HostedReplyRecovery: Codable, Equatable, Identifiable {
    let id: UUID
    let target: HostedThreadTarget
    let body: String
}

struct HostedResolutionAttempt: Codable, Equatable {
    let id: UUID
    let target: HostedThreadTarget
    let desired: Bool
}

struct HostedDraftRecord: Codable {
    var drafts: [HostedDraft] = []
    var summary = ""
    var uncertainty: UUID?
    var writeGeneration: UUID?
    var recoveryDrafts: [HostedDraft]?
    var replyRecoveries: [HostedReplyRecovery]?
    var resolutionAttempt: HostedResolutionAttempt?
    var retryApproval: HostedRevision?
}

/// A single atomic record per project, account and request. The filename derives from the
/// scope; the document contains private review text and is created only on user activity.
@MainActor
struct HostedDraftStore {
    let directory: URL

    func load(_ scope: HostedDraftScope) throws -> HostedDraftRecord {
        let file = try file(for: scope)
        do {
            return try JSONDecoder().decode(HostedDraftRecord.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return HostedDraftRecord()
        }
    }

    func save(_ record: HostedDraftRecord, for scope: HostedDraftScope) throws {
        let file = try file(for: scope)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
    }

    private func file(for scope: HostedDraftScope) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = SHA256.hash(data: try encoder.encode(scope))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined() + ".json")
    }
}

@MainActor
final class HostedReviewWriteGate {
    private var writing: Set<HostedDraftScope> = []

    func claim(_ scope: HostedDraftScope) -> Bool { writing.insert(scope).inserted }
    func release(_ scope: HostedDraftScope) { writing.remove(scope) }
    func contains(_ scope: HostedDraftScope) -> Bool { writing.contains(scope) }
}

@MainActor
struct HostedReviewServices {
    let connections: () -> [HostedConnection]
    let makeClient: (HostedConnection) throws -> any HostedReviewClient
    let drafts: HostedDraftStore
    let writeGate: HostedReviewWriteGate

    init(connections: @escaping () -> [HostedConnection],
         makeClient: @escaping (HostedConnection) throws -> any HostedReviewClient,
         drafts: HostedDraftStore, writeGate: HostedReviewWriteGate = HostedReviewWriteGate()) {
        self.connections = connections
        self.makeClient = makeClient
        self.drafts = drafts
        self.writeGate = writeGate
    }

    private static let liveWriteGate = HostedReviewWriteGate()

    static func live(connections: HostedConnectionStore) -> Self {
        Self(connections: { connections.connections }, makeClient: { connection in
            guard connections.connections.contains(connection),
                  let token = try connections.token(for: connection) else { throw HostedReviewError.credentials }
            return try liveClient(provider: connection.provider, baseURL: connection.baseURL, token: token)
        }, drafts: HostedDraftStore(directory: URL.applicationSupportDirectory
            .appendingPathComponent("Gitter", isDirectory: true)
            .appendingPathComponent("HostedReview", isDirectory: true)), writeGate: liveWriteGate)
    }

    static func liveClient(provider: HostedProvider, baseURL: URL, token: String) throws -> any HostedReviewClient {
        let http = try HostedHTTPClient(provider: provider, baseURL: baseURL, token: token)
        switch provider {
        case .gitHub: return GitHubReviewClient(http: http)
        case .gitLab: return GitLabReviewClient(http: http)
        }
    }
}
