import Darwin
import Foundation

extension CLIGitBackend {
    public func workingCopyReviewFiles(at root: URL) async throws -> [FileStatus] {
        let root = root.resolvingSymlinksInPath()
        let result = try await runWithEnvironment(
            ["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=none",
             "--find-renames", "--no-ahead-behind", "--"], cwd: root, extra: Self.reviewEnvironment)
        let data = try Self.reviewOutput(result)
        guard String(data: data, encoding: .utf8) != nil else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return Self.markingNestedRepositories(in: StatusParser.parse(data), under: root).files
    }

    public func workingCopyReviewDiff(at root: URL, file: FileStatus, staged: Bool) async throws -> [FileDiff] {
        guard let kind = staged ? file.staged : file.unstaged,
              kind != .unmerged, !file.isSubmodule, !file.isNestedRepository, !file.path.hasSuffix("/")
        else { return [] }
        let root = root.resolvingSymlinksInPath()
        var paths = [file.path]
        if kind == .renamed || kind == .copied, let source = file.originalPath { paths.append(source) }
        for path in paths {
            let components = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
            guard !components.contains(where: {
                $0.isEmpty || $0.elementsEqual("..".utf8) || $0.elementsEqual(".".utf8)
                    || String(decoding: $0, as: UTF8.self).lowercased() == ".git"
            }), !path.utf8.contains(0) else { throw CocoaError(.fileReadInvalidFileName) }
        }

        let format = ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--submodule=short",
                      "--src-prefix=a/", "--dst-prefix=b/", "--full-index", "--no-relative", "-U3",
                      "--output-indicator-new=+", "--output-indicator-old=-", "--output-indicator-context= "]
        if kind == .untracked {
            return try await untrackedReviewDiff(path: file.path, at: root, format: format, environment: Self.reviewEnvironment)
        }

        var environment = Self.reviewEnvironment
        environment["GIT_LITERAL_PATHSPECS"] = "0"
        let pathspecs = paths.flatMap { Self.reviewLeafPathspecs($0, among: paths) }
        let options = staged ? ["--cached"] : []
        let result = try await runWithEnvironment(format + options + ["--find-renames", "-l0", "--"] + pathspecs,
                                                  cwd: root, extra: environment)
        return DiffParser.parse(try Self.reviewOutput(result)).filter { $0.displayPath.utf8.elementsEqual(file.path.utf8) }
    }

    private static func reviewLeafPathspecs(_ path: String, among endpoints: [String]) -> [String] {
        // Literal pathspecs include all descendants. Excluding the trailing slash keeps
        // just the file, except when those descendants include the other rename endpoint.
        let directory = path + "/"
        guard endpoints.contains(where: { $0.utf8.starts(with: directory.utf8) }) else {
            return [":(top,literal)" + path, ":(top,exclude,literal)" + directory]
        }

        // For the ancestor in a → a/b, wildmatch the precise name by escaping the final
        // scalar and any glob metacharacters. Git also compares the raw pattern literally:
        // exclude that distinct spelling (e.g. a sibling named backslash-a).
        var spec = ""
        let scalars = path.unicodeScalars
        for index in scalars.indices {
            let scalar = scalars[index]
            if scalars.index(after: index) == scalars.endIndex || "\\*?[]".unicodeScalars.contains(scalar) {
                spec += "\\"
            }
            spec.unicodeScalars.append(scalar)
        }
        return [":(top,glob)" + spec, ":(top,exclude,literal)" + spec]
    }

    private static var reviewEnvironment: [String: String] {
        var environment = Self.withConfig("core.fsmonitor", "false", over: ProcessInfo.processInfo.environment)
        environment = Self.withConfig("diff.suppressBlankEmpty", "false", over: environment)
        environment = Self.withConfig("core.quotePath", "true", over: environment)
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_LITERAL_PATHSPECS"] = "1"
        for key in ["GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS"] {
            environment[key] = "0"
        }
        return environment
    }

    private static func reviewOutput(_ result: ProcessRunner.StreamedResult) throws -> Data {
        // An unreadable tracked file can produce a deletion with exit zero and a diagnostic.
        guard result.stderr.isEmpty else {
            throw GitError.commandFailed(exitCode: result.exitCode, stderr: result.stderr)
        }
        return result.stdout
    }

    private func untrackedReviewDiff(path: String, at root: URL, format: [String],
                                     environment: [String: String]) async throws -> [FileDiff] {
        // A live directory opposite /dev/null makes --no-index open its child named "null".
        // Give Git a private regular file or symlink instead, even if the selection changes type.
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        guard root.path != "/", root.path != temporary.path,
              !temporary.path.utf8.starts(with: (root.path + "/").utf8) else { throw CocoaError(.fileReadUnknown) }
        let directory = temporary.appendingPathComponent("gitter-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        // Keep the same repository config, attribute precedence and path spelling. Only
        // the chosen leaf and its ancestor .gitattributes files are needed in this worktree.
        let parts = path.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
        let baseline = directory.appendingPathComponent("baseline", isDirectory: true)
        let worktree = directory.appendingPathComponent("worktree", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: false)
        var folder = worktree
        var prefix = ""
        for part in parts {
            let attributes = prefix + ".gitattributes"
            if !attributes.utf8.elementsEqual(path.utf8) {
                do {
                    try Self.copyUntrackedReviewLeaf(attributes, at: root, to: folder.appendingPathComponent(".gitattributes"))
                } catch let error as POSIXError where error.code == .ENOENT { }
            }
            prefix += part
            if prefix.utf8.elementsEqual(path.utf8) { break }
            prefix += "/"
            folder.appendPathComponent(part, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        // Copy this private attributes-only tree before adding the selected leaf. The
        // two-operand diff works on Git versions without --no-index pathspec support.
        try FileManager.default.copyItem(at: worktree, to: baseline)
        try Self.copyUntrackedReviewLeaf(path, at: root, to: worktree.appendingPathComponent(path))
        var local = environment
        let admin = try await runWithEnvironment(["rev-parse", "--absolute-git-dir"], cwd: root, extra: environment)
        let bytes = try Self.reviewOutput(admin)
        guard bytes.last == 10, let gitDir = String(validating: bytes.dropLast(), as: UTF8.self)
        else { throw CocoaError(.fileReadInvalidFileName) }
        local["GIT_DIR"] = gitDir
        local["GIT_WORK_TREE"] = worktree.path
        // With two directory operands Git lstats the selected entry during its walk. A
        // symlink to a directory is shown as a link, even if its target contains "null".
        let result = try await runWithEnvironment(format + ["--no-index", "--", "../baseline", "."],
                                                  cwd: worktree, extra: local, allowedExitCodes: [1])
        let files = DiffParser.parse(try Self.reviewOutput(result))
        guard files.count == 1, let file = files.first, file.kind == .added else { throw CocoaError(.fileReadUnknown) }
        return [FileDiff(oldPath: nil, newPath: path, kind: .added, isBinary: file.isBinary, hunks: file.hunks,
                         oldBlob: file.oldBlob, newBlob: file.newBlob, isValidUTF8: file.isValidUTF8)]
    }

    private static func copyUntrackedReviewLeaf(_ path: String, at root: URL, to destination: URL) throws {
        let components = path.utf8.split(separator: 47)
        guard let name = components.last else { throw CocoaError(.fileReadInvalidFileName) }
        let leaf = String(decoding: name, as: UTF8.self)
        let repository = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard repository >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(repository) }
        let parent = components.dropLast().map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
        let directory = openat(repository, parent.isEmpty ? "." : parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(directory) }

        var info = stat()
        guard fstatat(directory, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        switch info.st_mode & S_IFMT {
        case S_IFLNK:
            var target = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let length = readlinkat(directory, leaf, &target, target.count - 1)
            guard length >= 0, length < target.count - 1, symlink(target, destination.path) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        case S_IFREG:
            let source = openat(directory, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard source >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            defer { close(source) }
            guard fstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
            let copy = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600 | (info.st_mode & 0o100))
            guard copy >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            defer { close(copy) }
            guard fcopyfile(source, copy, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        default:
            throw POSIXError(.ENOTSUP)
        }
    }
}
