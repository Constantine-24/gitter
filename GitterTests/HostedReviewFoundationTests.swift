import Foundation
import GitCore
import Testing
@testable import Gitter

struct HostedReviewFoundationTests {
    @Test func matchesOnlyFetchURLsAndExplicitGitLabInstances() throws {
        let gitLab = HostedConnection(
            provider: .gitLab, baseURL: try #require(URL(string: "https://git.example.test/team")),
            identity: HostedIdentity(id: "1", username: "reviewer"))
        let remotes = [
            Remote(name: "origin", fetchURL: "git@github.com:Owner/Repo.git", pushURL: nil),
            Remote(name: "upstream", fetchURL: "https://git.example.test/team/group/sub/other.git", pushURL: nil),
            Remote(name: "duplicate", fetchURL: "https://github.com/owner/repo.git", pushURL: nil),
            Remote(name: "other", fetchURL: "https://unknown.example.test/team/repo.git", pushURL: nil),
            Remote(name: "prefix-lookalike", fetchURL: "https://git.example.test/teams/group/repo.git", pushURL: nil),
            Remote(name: "user-info", fetchURL: "https://secret@github.com/owner/private.git", pushURL: nil),
            Remote(name: "push-only", fetchURL: nil, pushURL: "https://github.com/owner/ignored.git")
        ]

        #expect(HostedRemote.candidates(remotes: remotes, connections: [gitLab]) == [
            HostedProject(provider: .gitHub, baseURL: try #require(URL(string: "https://github.com")), path: "Owner/Repo"),
            HostedProject(provider: .gitLab, baseURL: gitLab.baseURL, path: "group/sub/other")
        ])
    }

    @Test func pastedURLMustNameTheChosenProjectOnItsConfiguredBase() throws {
        let project = HostedProject(
            provider: .gitLab, baseURL: try #require(URL(string: "https://git.example.test:8443/team")),
            path: "group/sub/repo")
        #expect(HostedRemote.requestNumber(from: "https://git.example.test:8443/team/group/sub/repo/-/merge_requests/42", in: project) == 42)
        #expect(HostedRemote.requestNumber(from: "https://git.example.test:8443/team/group/sub/repo/-/merge_requests/42/diffs?file=x#note_1", in: project) == 42)
        for rejected in [
            "http://git.example.test:8443/team/group/sub/repo/-/merge_requests/42",
            "https://git.example.test/team/group/sub/repo/-/merge_requests/42",
            "https://git.example.test:8443/team/group/sub/other/-/merge_requests/42",
            "https://git.example.test:8443/teams/group/sub/repo/-/merge_requests/42",
            "https://git.example.test:8443/team/group%2fsub/repo/-/merge_requests/42",
            "https://git.example.test:8443/team/group/sub/repo/-/merge_requests/0",
            "https://git.example.test:8443/team/group/sub/repo/-/merge_requests/42/edit"
        ] {
            #expect(HostedRemote.requestNumber(from: rejected, in: project) == nil)
        }
        let gitHub = HostedProject(provider: .gitHub, baseURL: try #require(URL(string: "https://github.com")), path: "Owner/Repo")
        #expect(HostedRemote.requestNumber(from: "https://github.com/owner/repo/pull/5/files#diff-test", in: gitHub) == 5)
        #expect(HostedRemote.requestNumber(from: "https://github.com/owner/repo/pull/5/files/6", in: gitHub) == nil)
    }

    @Test func connectionBasesAreCanonicalAndRestrictedToSupportedProviders() {
        #expect(HostedRemote.baseURL(for: .gitHub, input: "HTTPS://GitHub.com:443/")?.absoluteString == "https://github.com")
        #expect(HostedRemote.baseURL(for: .gitLab, input: "https://git.example.test:8443/team/")?.absoluteString == "https://git.example.test:8443/team")
        for bad in ["https://github.com.evil.test", "https://enterprise.example.test", "https://github.com/api/v3", "https://github.com:8443"] {
            #expect(HostedRemote.baseURL(for: .gitHub, input: bad) == nil)
        }
        for bad in ["http://git.example.test", "https://user:secret@git.example.test", "https://git.example.test/team/%2e%2e", "https://git.example.test/team%2fextra", "https://git.example.test/team?token=secret", "https://gitlab.com/team"] {
            #expect(HostedRemote.baseURL(for: .gitLab, input: bad) == nil)
        }
    }

    @Test func invalidProjectOnMostSpecificGitLabBaseDoesNotFallBackToParentInstance() throws {
        let identity = HostedIdentity(id: "1", username: "reviewer")
        let root = HostedConnection(provider: .gitLab, baseURL: try #require(URL(string: "https://git.example.test")), identity: identity)
        let team = HostedConnection(provider: .gitLab, baseURL: try #require(URL(string: "https://git.example.test/team")), identity: identity)
        let shortRemote = Remote(name: "origin", fetchURL: "https://git.example.test/team/repo.git", pushURL: nil)
        #expect(HostedRemote.candidates(remotes: [shortRemote], connections: [root, team]).isEmpty)
    }

    @Test func gitLabNamespacesAreEncodedAsOneAPISegment() throws {
        let base = try #require(URL(string: "https://git.example.test:8443/team"))
        let url = try HostedHTTPClient.apiURL(
            provider: .gitLab, baseURL: base, path: ["projects", "group/sub/répo", "merge_requests"],
            query: [URLQueryItem(name: "label", value: "x+y&z")])
        #expect(url.absoluteString == "https://git.example.test:8443/team/api/v4/projects/group%2Fsub%2Fr%C3%A9po/merge_requests?label=x%2By%26z")
        #expect(throws: HostedReviewError.invalidEndpoint) {
            try HostedHTTPClient.apiURL(provider: .gitLab, baseURL: base, path: ["..", "projects"])
        }
        let wrongBase = try #require(URL(string: "https://api.github.com"))
        #expect(throws: HostedReviewError.invalidEndpoint) {
            try HostedHTTPClient.apiURL(provider: .gitHub, baseURL: wrongBase, path: ["user"])
        }
    }

    @Test func errorResponseAndTransportFailuresExposeOnlySafeTypes() async throws {
        let denied = HostedHTTPClient { _, _, _, _ in
            HostedHTTPResponse(data: Data("credential fixture-secret".utf8),
                               headers: ["Location": "https://example.test/fixture-secret"], status: 403)
        }
        await #expect(throws: HostedHTTPError(status: 403)) {
            try await denied.request("GET", path: ["user"])
        }
        let redirected = HostedHTTPClient { _, _, _, _ in
            HostedHTTPResponse(data: Data(), headers: ["Location": "https://example.test/fixture-secret"], status: 302)
        }
        await #expect(throws: HostedHTTPError(status: 302)) {
            try await redirected.request("GET", path: ["user"])
        }
        let failed = HostedHTTPClient { _, _, _, _ in
            throw URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://fixture.test/fixture-secret")!])
        }
        await #expect(throws: HostedReviewError.transport) {
            try await failed.request("GET", path: ["user"])
        }
        let cancelled = HostedHTTPClient { _, _, _, _ in throw URLError(.cancelled) }
        await #expect(throws: CancellationError.self) {
            try await cancelled.request("GET", path: ["user"])
        }
    }

    @Test func boundedResponsesAndCaseInsensitiveHeaders() async throws {
        let client = HostedHTTPClient { _, _, _, _ in
            HostedHTTPResponse(data: Data(), headers: ["X-Next-Page": "2"])
        }
        let response = try await client.request("GET", path: ["items"])
        #expect(response.header("x-next-PAGE") == "2")
        let large = HostedHTTPClient { _, _, _, _ in
            HostedHTTPResponse(data: Data(count: 16 * 1024 * 1024 + 1))
        }
        await #expect(throws: HostedReviewError.responseTooLarge) {
            try await large.request("GET", path: ["items"])
        }
    }

    @Test func providersRejectAProjectOutsideTheTransportEndpoint() async throws {
        let installed = URL(string: "https://git.example.test/install")!
        let otherMount = URL(string: "https://git.example.test/another")!
        let unrelated = URL(string: "https://other.example.test/install")!
        let bound = HostedHTTPClient(expectedEndpoint: (.gitLab, installed)) { _, _, _, _ in
            Issue.record("A mismatched project reached the bound transport")
            return HostedHTTPResponse(data: Data("[]".utf8))
        }
        let gitLab = GitLabReviewClient(http: bound)
        for endpoint in [otherMount, unrelated] {
            let project = HostedProject(provider: .gitLab, baseURL: endpoint, path: "org/repo")
            await #expect(throws: HostedReviewError.invalidEndpoint) { try await gitLab.openRequests(in: project) }
        }
        let gitHub = GitHubReviewClient(http: bound)
        let project = HostedProject(provider: .gitHub, baseURL: HostedRemote.gitHubBase, path: "org/repo")
        await #expect(throws: HostedReviewError.invalidEndpoint) { try await gitHub.openRequests(in: project) }
    }

    @Test func diffKeepsActualPathsAndLineNumbersWithoutOfferingPatchCopy() throws {
        let file = HostedFile(oldPath: "old name", newPath: "new\nname", kind: .renamed,
                              patch: "@@ -8,2 +8,2 @@\n-old\r\n+new\r\n context\n")
        let parsed = try #require(file.parsedDiff)
        let hunk = try #require(parsed.hunks.first)
        #expect(parsed.kind == .renamed)
        #expect(parsed.oldPath == "old name")
        #expect(parsed.newPath == "new\nname")
        #expect(!parsed.canCopyClipboardPatch)
        #expect(hunk.lines.map(\.oldNumber) == [8, nil, 9])
        #expect(hunk.lines.map(\.newNumber) == [nil, 8, 9])
        #expect(hunk.lines.map(\.text) == ["old\r", "new\r", "context"])
    }

    @Test(arguments: [
        "@@ -1,2 +1,2 @@\n-old\n+new", // Truncated context
        "@@ -1 +1 @@\n-old\n+new\n+excess", // Extra changed line
        "@@ -1 +1 @@\n-old\n+new\nignored", // Unparsed trailer
        "@@ -1 +1 @@\n-old\n+new\n@@ malformed\n-old\n+new", // Invalid second hunk
        "@@ -9223372036854775807 +1 @@\n-old\n+new", // Overflow if passed through
        "@@ -18446744073709551616 +1 @@\n-old\n+new", // Invalid range
        "@@ -1 +1 @@\n-old\n+new\n@@ -1 +1 @@\n-old\n+duplicate", // Overlapping ranges
        "@@ -8 +12 @@\n-old\n+new", // Missing changed lines before the first hunk
        "@@ -1 +1 @@\n-old\n+new\n@@ -3 +4 @@\n-old\n+new", // Missing changed lines between hunks
        "@@ -0 +1 @@\n-old\n+new", // Nonempty range starts at zero
        "Binary files a/f and b/f differ"
    ]) func unusablePatchesCannotProduceAnchors(patch: String) {
        #expect(HostedFile(oldPath: "f", newPath: "f", kind: .modified, patch: patch).parsedDiff == nil)
    }

    @Test func explicitOmissionSuppressesEvenAvailableLookingText() {
        let file = HostedFile(oldPath: nil, newPath: "f", kind: .added, patch: "@@ -0,0 +1 @@\n+new", omission: "Too large")
        #expect(file.parsedDiff == nil)
    }

    @Test func oversizedPatchCannotProduceAnchors() {
        let patch = "@@ -0,0 +1,60000 @@\n" + String(repeating: "+x\n", count: 60_000)
        #expect(HostedFile(oldPath: nil, newPath: "f", kind: .added, patch: patch).parsedDiff == nil)
    }

    @Test func consecutiveZeroLengthAndNonemptyRangesKeepTheirCoordinates() throws {
        let patch = "@@ -0,0 +1 @@\n+new\n@@ -1 +2 @@\n-old\n\\ No newline at end of file\n+replacement\n"
        let diff = try #require(HostedFile(oldPath: "f", newPath: "f", kind: .modified, patch: patch).parsedDiff)
        #expect(diff.hunks.map(\.oldCount) == [0, 1])
        #expect(diff.hunks.flatMap(\.lines).map(\.newNumber) == [1, nil, nil, 2])
    }

    @MainActor @Test func persistsIdentityAndKeepsTokensOnlyInCredentialStore() throws {
        let suiteName = "HostedReviewFoundationTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let credentials = TestHostedCredentials()
        let store = HostedConnectionStore(defaults: defaults, credentials: credentials)
        let connection = HostedConnection(
            provider: .gitHub, baseURL: try #require(URL(string: "https://github.com")),
            identity: HostedIdentity(id: "1", username: "reviewer"))
        try store.save(connection, token: "fixture-secret")
        let reopened = HostedConnectionStore(defaults: defaults, credentials: credentials)
        #expect(reopened.connections == [connection])
        #expect(try reopened.token(for: connection) == "fixture-secret")
        #expect(!(defaults.persistentDomain(forName: suiteName) ?? [:]).values.contains { value in
            let text = (value as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: value)
            return text.contains("fixture-secret")
        })
        try reopened.remove(connection)
        #expect(reopened.connections.isEmpty)
        #expect(try reopened.token(for: connection) == nil)
    }

    @MainActor @Test(arguments: [HostedProvider.gitHub, .gitLab])
    func connectionSetupVerifiesTheSelectedEndpointBeforeSaving(provider: HostedProvider) async throws {
        let suite = "HostedReviewConnectionSetup.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HostedConnectionStore(defaults: defaults, credentials: TestHostedCredentials())
        let setup = HostedConnectionSetup()
        let identity = HostedIdentity(id: "1", username: "reviewer")
        let endpoint = provider == .gitHub ? HostedRemote.gitHubBase
            : try #require(URL(string: "https://git.example.test:8443/team"))

        setup.startAdding()
        setup.provider = provider
        setup.address = "https://GIT.example.test:8443/team/"
        setup.token = "fixture-token"
        let saved = await setup.connect(to: store, isProviderWriting: { false }) { selected, base, token in
            #expect(selected == provider)
            #expect(base == endpoint)
            #expect(token == "fixture-token")
            #expect(store.connections.isEmpty)
            return identity
        }

        let account = HostedConnection(provider: provider, baseURL: endpoint, identity: identity)
        #expect(saved)
        #expect(store.connections == [account])
        #expect(try store.token(for: account) == "fixture-token")
        #expect(!setup.isAdding)
        #expect(setup.token.isEmpty)
    }

    @MainActor @Test func connectionSetupErasesTokenOnScopeChangeAndRejectsAnInvalidAddress() async throws {
        let suite = "HostedReviewConnectionSetup.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HostedConnectionStore(defaults: defaults, credentials: TestHostedCredentials())
        let setup = HostedConnectionSetup()

        setup.startAdding()
        setup.token = "github-fixture"
        setup.provider = .gitLab
        #expect(setup.token.isEmpty)
        setup.token = "gitlab-fixture"
        setup.address = "http://git.example.test"
        #expect(setup.token.isEmpty)
        setup.token = "new-fixture"
        let saved = await setup.connect(to: store, isProviderWriting: { false }) { _, _, _ in
            Issue.record("The invalid address reached account verification")
            return HostedIdentity(id: "1", username: "reviewer")
        }

        #expect(!saved)
        #expect(setup.isAdding)
        #expect(setup.problem == HostedReviewWording.error(HostedReviewError.invalidEndpoint))
        #expect(store.connections.isEmpty)
    }

    @MainActor @Test func staleVerificationCannotSaveAfterBackAndReopeningTheSameForm() async throws {
        let suite = "HostedReviewConnectionSetup.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HostedConnectionStore(defaults: defaults, credentials: TestHostedCredentials())
        let setup = HostedConnectionSetup()

        setup.startAdding()
        setup.token = "fixture-token"
        var verified = false
        let saved = await setup.connect(to: store, isProviderWriting: { false }) { _, _, _ in
            verified = true
            setup.cancelAdding()
            #expect(setup.token.isEmpty)
            setup.startAdding()
            setup.token = "fixture-token"
            return HostedIdentity(id: "1", username: "reviewer")
        }

        #expect(verified)
        #expect(!saved)
        #expect(store.connections.isEmpty)
        #expect(setup.isAdding)
        #expect(setup.token == "fixture-token")
    }

    @MainActor @Test func connectionSetupRetainsTheVerifiedTokenWhenSavingFails() async throws {
        let suite = "HostedReviewConnectionSetup.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentials = TestHostedCredentials()
        credentials.allowsSaving = false
        let store = HostedConnectionStore(defaults: defaults, credentials: credentials)
        let setup = HostedConnectionSetup()
        let identity = HostedIdentity(id: "1", username: "reviewer")
        let account = HostedConnection(provider: .gitHub, baseURL: HostedRemote.gitHubBase, identity: identity)

        setup.startAdding()
        setup.token = "fixture-token"
        let saved = await setup.connect(to: store, isProviderWriting: { false }) { _, _, _ in identity }

        #expect(!saved)
        #expect(setup.isAdding)
        #expect(setup.token == "fixture-token")
        #expect(setup.problem == "Gitter could not save the token in Keychain. Try connecting again.")
        #expect(store.connections.isEmpty)
        #expect(try store.token(for: account) == nil)

        credentials.allowsSaving = true
        let retried = await setup.connect(to: store, isProviderWriting: { false }) { _, _, _ in identity }

        #expect(retried)
        #expect(!setup.isAdding)
        #expect(setup.token.isEmpty)
        #expect(setup.problem == nil)
        #expect(store.connections == [account])
        #expect(try store.token(for: account) == "fixture-token")
    }
}

@MainActor
private final class TestHostedCredentials: HostedCredentialStore {
    private var tokens: [String: String] = [:]
    var allowsSaving = true

    func token(account: String) throws -> String? { tokens[account] }
    func save(token: String, account: String) throws {
        guard allowsSaving else { throw HostedReviewError.credentials }
        tokens[account] = token
    }
    func remove(account: String) throws { tokens.removeValue(forKey: account) }
}
