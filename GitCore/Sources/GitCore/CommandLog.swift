import Foundation

/// Where `CLIGitBackend` reports each git call it ran, once, after it ended. Called on whatever
/// thread the call ended on; an implementation must not block.
public protocol CommandLog: Sendable {
    func record(_ entry: CommandLogEntry)
}

/// The default: records nothing.
public struct NoCommandLog: CommandLog {
    public init() {}
    public func record(_ entry: CommandLogEntry) {}
}

public struct CommandLogEntry: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// `run`'s success: an exit of 0 or of an allowed code, which `run` does not tell apart.
        case succeeded
        /// The code the streaming seams returned, or the one a `GitError.commandFailed` carries.
        case exitCode(Int32)
        /// A git ended by a signal (`CLIGitBackend.wasKilledBySignal`).
        case killed
        case launchFailed(String)
        case cancelled
        /// Thrown before git was launched (`GitError.tooManyArguments`).
        case refusedBeforeLaunch(String)
    }

    public let started: Date
    public let duration: Duration
    public let directory: String
    /// Redacted by Git argument role. More than
    /// the argument threshold are cut to the first shown arguments plus a count of the rest.
    public let arguments: [String]
    public let outcome: Outcome
    /// For a failed outcome, redacted stderr up to the byte limit on a character boundary.
    /// An ellipsis marks truncation. Empty stderr and successful outcomes have no stderr entry.
    public let stderr: String?

    public static let argumentThreshold = 40
    public static let argumentsShown = 20
    public static let stderrLimit = 2048

    /// Applies the redaction and the cuts. The only initializer.
    public init(started: Date, duration: Duration, directory: URL, rawArguments: [String],
                outcome: Outcome, rawStderr: String) {
        self.started = started
        self.duration = duration
        self.directory = directory.path
        self.arguments = Self.shown(rawArguments)
        self.outcome = Self.shown(outcome)
        switch outcome {
        case .succeeded, .exitCode(0):
            self.stderr = nil
        default:
            self.stderr = Self.shown(stderr: rawStderr)
        }
    }

    static func shown(_ arguments: [String]) -> [String] {
        let count = arguments.count > argumentThreshold ? argumentsShown : arguments.count
        let shown = DiagnosticRedaction.arguments(arguments, showing: count)
        guard count < arguments.count else { return shown }
        return shown + ["… and \(arguments.count - count) more"]
    }

    /// The outcome's own strings (a launch failure's message, a refusal's description) redacted and
    /// cut like stderr, so no field carries a raw credential.
    static func shown(_ outcome: Outcome) -> Outcome {
        switch outcome {
        case .launchFailed(let message): .launchFailed(shown(stderr: message) ?? "")
        case .refusedBeforeLaunch(let message): .refusedBeforeLaunch(shown(stderr: message) ?? "")
        default: outcome
        }
    }

    static func shown(stderr: String) -> String? {
        let redacted = DiagnosticRedaction.prose(stderr)
        guard !redacted.isEmpty else { return nil }
        guard redacted.utf8.count > stderrLimit else { return redacted }
        var kept = ""
        var bytes = 0
        for character in redacted {
            let size = character.utf8.count
            if bytes + size > stderrLimit { break }
            kept.append(character)
            bytes += size
        }
        return kept + "…"
    }
}
