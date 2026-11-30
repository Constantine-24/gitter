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

    var canSetStashVisibility: Bool { stashCommonDirectory != nil }

    @discardableResult
    func setStashHidden(_ hidden: Bool, sha: String) -> Bool {
        guard stashes.contains(where: { $0.sha == sha }), let directory = stashCommonDirectory else { return false }
        stashVisibility.setHidden(hidden, sha: sha, in: directory)
        if hidden, selection == .stash(sha) { select(.workingCopy) }
        return true
    }

    private var stashCommonDirectory: String? {
        // Git can override the on-disk layout when Gitter inherits these environment variables.
        guard !isClosed, let root, getenv("GIT_DIR") == nil, getenv("GIT_COMMON_DIR") == nil else { return nil }
        return StashRepositoryIdentity.commonDirectory(at: root)
    }
}

private enum StashRepositoryIdentity {
    static func commonDirectory(at root: URL) -> String? {
        // Read the current .git entry. The watcher uses the layout captured when the window opened.
        let dotGit = root.appending(path: ".git").path
        var entry = stat()
        guard stat(dotGit, &entry) == 0 else { return nil }
        let gitDirectory = entry.st_mode & S_IFMT == S_IFDIR
            ? canonicalDirectory(dotGit)
            : directoryNamed(in: dotGit, after: "gitdir: ", relativeTo: root.path)
        guard let gitDirectory else { return nil }

        let marker = gitDirectory + "/commondir"
        let common: String
        // A broken symlink or failed read must not look like an absent commondir.
        if lstat(marker, &entry) == 0 {
            guard let target = directoryNamed(in: marker, relativeTo: gitDirectory) else { return nil }
            common = target
        } else {
            guard errno == ENOENT else { return nil }
            common = gitDirectory
        }
        guard isAccessibleDirectory(common + "/objects"), isAccessibleDirectory(common + "/refs") else { return nil }
        return common
    }

    private static func directoryNamed(in marker: String, after prefix: String = "", relativeTo base: String) -> String? {
        var entry = stat()
        guard stat(marker, &entry) == 0, entry.st_mode & S_IFMT == S_IFREG,
            var bytes = try? Data(contentsOf: URL(fileURLWithPath: marker))
        else { return nil }
        // Both Git path files strip trailing CR and LF. A space at the end is part of the path.
        while let last = bytes.last, last == 13 || last == 10 {
            bytes.removeLast()
        }
        guard bytes.starts(with: prefix.utf8) else { return nil }
        let location = bytes.dropFirst(prefix.utf8.count)
        guard !location.isEmpty, !location.contains(0), let path = String(validating: location, as: UTF8.self) else {
            return nil
        }
        return canonicalDirectory(path.hasPrefix("/") ? path : base + "/" + path)
    }

    private static func canonicalDirectory(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        guard let directory = String(validatingCString: resolved), isAccessibleDirectory(directory) else { return nil }
        return directory
    }

    private static func isAccessibleDirectory(_ path: String) -> Bool {
        var entry = stat()
        return stat(path, &entry) == 0 && entry.st_mode & S_IFMT == S_IFDIR && access(path, R_OK | X_OK) == 0
    }
}
