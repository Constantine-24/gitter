import Darwin
import Foundation
import Observation

@Observable @MainActor
final class StashVisibility {
    private static let defaultsKey = "hiddenStashSHAsByCommonDirectory"

    private let defaults: UserDefaults
    private var hiddenByDirectory: [String: [String]]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        hiddenByDirectory = Self.read(from: defaults)
    }

    fileprivate func hiddenSHAs(in directory: String) -> Set<String> {
        Set(hiddenByDirectory[directory] ?? [])
    }

    fileprivate func setHidden(_ hidden: Bool, sha: String, in directory: String) {
        // Merge the one change with the latest payload before saving it in a single write.
        let stored = Self.read(from: defaults)
        var updated = stored
        var shas = Set(stored[directory] ?? [])
        if hidden {
            shas.insert(sha)
        } else {
            shas.remove(sha)
        }
        updated[directory] = shas.isEmpty ? nil : shas.sorted()
        if updated != stored { defaults.set(updated, forKey: Self.defaultsKey) }
        if updated != hiddenByDirectory { hiddenByDirectory = updated }
    }

    private static func read(from defaults: UserDefaults) -> [String: [String]] {
        defaults.dictionary(forKey: defaultsKey)?.compactMapValues { $0 as? [String] } ?? [:]
    }
}

extension RepositoryStore {
    /// Visibility is presentation state. The raw Git list in `stashes` remains authoritative.
    var hiddenStashSHAs: Set<String> {
        guard !stashes.isEmpty, let directory = stashCommonDirectory else { return [] }
        return stashVisibility.hiddenSHAs(in: directory).intersection(stashes.lazy.map(\.sha))
    }

    @discardableResult
    func setStashHidden(_ hidden: Bool, sha: String) -> Bool {
        guard stashes.contains(where: { $0.sha == sha }), let directory = stashCommonDirectory else { return false }
        stashVisibility.setHidden(hidden, sha: sha, in: directory)
        return true
    }

    private var stashCommonDirectory: String? {
        // Git can override the on-disk layout when Gitter inherits these environment variables.
        guard !isClosed, getenv("GIT_DIR") == nil, getenv("GIT_COMMON_DIR") == nil else { return nil }
        return directories?.verifiedStashCommonDirectory
    }
}

private extension RepositoryDirectories {
    var verifiedStashCommonDirectory: String? {
        let gitPath = gitDirectory.path
        let marker = gitPath + "/commondir"
        let candidate: String
        var entry = stat()
        // A broken symlink or failed read must not look like an absent commondir.
        if lstat(marker, &entry) == 0 {
            guard stat(marker, &entry) == 0, entry.st_mode & S_IFMT == S_IFREG,
                var bytes = try? Data(contentsOf: URL(fileURLWithPath: marker))
            else { return nil }
            // Git strips trailing CR and LF and treats the remaining bytes as the path.
            while let last = bytes.last, last == 13 || last == 10 {
                bytes.removeLast()
            }
            guard !bytes.isEmpty, !bytes.contains(0), let path = String(validating: bytes, as: UTF8.self) else {
                return nil
            }
            candidate = path.hasPrefix("/") ? path : gitPath + "/" + path
        } else {
            guard errno == ENOENT, !isLinkedWorktree else { return nil }
            candidate = gitPath
        }

        guard let resolved = realpath(candidate, nil) else { return nil }
        defer { free(resolved) }
        guard let common = String(validatingCString: resolved),
            Self.isAccessibleDirectory(common),
            Self.isAccessibleDirectory(common + "/objects"),
            Self.isAccessibleDirectory(common + "/refs")
        else { return nil }
        return common
    }

    static func isAccessibleDirectory(_ path: String) -> Bool {
        var entry = stat()
        return stat(path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFDIR && access(path, R_OK | X_OK) == 0
    }
}
