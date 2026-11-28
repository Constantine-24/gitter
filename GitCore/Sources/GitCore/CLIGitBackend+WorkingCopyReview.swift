import Foundation

public enum WorkingCopyReviewError: Error, Equatable, Sendable {
    case patchTooLarge
}

extension CLIGitBackend {
    private static let reviewPatchByteLimit = 8 * 1024 * 1024
    private static let reviewPatchLineLimit = 50_000

    public func workingCopyReviewFiles(at root: URL) async throws -> [FileStatus] {
        let root = root.resolvingSymlinksInPath()
        let result = try await runWithEnvironment(
            ["status", "--porcelain=v2", "-z", "--untracked-files=all", "--ignore-submodules=none",
             "--find-renames", "--no-ahead-behind", "--"], cwd: root, extra: Self.reviewEnvironment())
        let data = try Self.reviewOutput(result)
        guard String(data: data, encoding: .utf8) != nil else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return Self.markingNestedRepositories(in: StatusParser.parse(data), under: root).files
    }

    public func workingCopyReviewDiff(at root: URL, file: FileStatus, staged: Bool) async throws -> [FileDiff] {
        guard let kind = staged ? file.staged : file.unstaged,
              kind != .unmerged, !file.involvesSubmodule(staged: staged), !file.isNestedRepository, !file.path.hasSuffix("/")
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
            // A trailing-slash exclusion on a symlink makes git add report "beyond a
            // symbolic link". The exact glob also excludes descendants of a stale directory.
            let pathspecs = Self.exactReviewGlob(file.path)
            // Git falls back to indexed attributes when a worktree .gitattributes is
            // missing. Copy the live index, then register the leaf only if still untracked.
            return try await withClipboardExportIndex(at: root) { temporaryIndex, environment in
                try await copyWorkingIndex(at: root, to: temporaryIndex)
                let index = Self.reviewEnvironment(over: environment)
                let listLeaf = ["ls-files", "--stage", "-z", "--"] + pathspecs
                let before = try await runWithEnvironment(listLeaf, cwd: root, extra: index)
                guard try Self.reviewOutput(before).isEmpty else { throw CocoaError(.fileReadUnknown) }
                let add = try await registerIntentToAdd(pathspecs: pathspecs, at: root,
                                                        temporaryIndex: temporaryIndex, environment: index)
                _ = try Self.reviewOutput(add)
                let list = try await runWithEnvironment(listLeaf, cwd: root, extra: index)
                let entries = Self.indexRecords(try Self.reviewOutput(list))
                guard entries.count == 1, let entry = entries.first, entry.stage == "0",
                      entry.path.utf8.elementsEqual(file.path.utf8), ["100644", "100755", "120000"].contains(entry.mode)
                else { throw CocoaError(.fileReadUnknown) }

                let result = try await runWithEnvironment(format + ["--ita-invisible-in-index", "--"] + pathspecs,
                                                          cwd: root, extra: index, stdoutLimit: Self.reviewPatchByteLimit)
                let files = try Self.reviewPatch(result)
                guard files.count == 1, let section = files.first, section.kind == .added,
                      section.displayPath.utf8.elementsEqual(file.path.utf8)
                else { throw CocoaError(.fileReadUnknown) }
                return files
            }
        }

        let pathspecs = paths.flatMap { Self.reviewLeafPathspecs($0, among: paths) }
        let options = staged ? ["--cached"] : []
        let result = try await runWithEnvironment(format + options + ["--find-renames", "-l0", "--"] + pathspecs,
                                                  cwd: root, extra: Self.reviewEnvironment(), stdoutLimit: Self.reviewPatchByteLimit)
        return try Self.reviewPatch(result).filter { $0.displayPath.utf8.elementsEqual(file.path.utf8) }
    }

    private static func reviewLeafPathspecs(_ path: String, among endpoints: [String]) -> [String] {
        // Literal pathspecs include all descendants. Excluding the trailing slash keeps
        // just the file, except when those descendants include the other rename endpoint.
        let directory = path + "/"
        guard endpoints.contains(where: { $0.utf8.starts(with: directory.utf8) }) else {
            return [":(top,literal)" + path, ":(top,exclude,literal)" + directory]
        }

        return exactReviewGlob(path)
    }

    /// Escape the final scalar to require a wildcard match even for plain names. Git
    /// also compares the raw pattern literally, so exclude that distinct spelling.
    private static func exactReviewGlob(_ path: String) -> [String] {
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

    private static func reviewEnvironment(over inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = Self.withConfig("core.fsmonitor", "false", over: inherited)
        environment = Self.withConfig("core.safecrlf", "false", over: environment)
        environment = Self.withConfig("diff.suppressBlankEmpty", "false", over: environment)
        environment = Self.withConfig("core.quotePath", "true", over: environment)
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_LITERAL_PATHSPECS"] = "0"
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

    private static func reviewPatch(_ result: ProcessRunner.StreamedResult) throws -> [FileDiff] {
        let data = try reviewOutput(result)
        guard !result.stdoutWasTruncated else { throw WorkingCopyReviewError.patchTooLarge }
        var lines = 0
        for byte in data where byte == 10 {
            lines += 1
            if lines > reviewPatchLineLimit { throw WorkingCopyReviewError.patchTooLarge }
        }
        return DiffParser.parse(data)
    }
}
