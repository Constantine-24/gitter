import Foundation
import GitCore

enum HostedPatch {
    private static let maximumBytes = 4 * 1024 * 1024
    private static let maximumLines = 50_000

    static func hunks(in patch: String) -> [Hunk]? {
        // The providers return hunk bodies. Validate the ranges before DiffParser increments
        // their line numbers, and reject fragments whose declared counts do not match their text.
        guard patch.utf8.count <= maximumBytes, !patch.utf8.contains(0) else { return nil }
        var lines = patch.utf8.split(separator: UInt8(ascii: "\n"), maxSplits: maximumLines + 1, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count <= maximumLines else { return nil }

        var previous: HunkBody?
        var hunkCount = 0
        for line in lines {
            if line.first == UInt8(ascii: "@") {
                let oldEnd = previous?.old.upperBound ?? 0
                let newEnd = previous?.new.upperBound ?? 0
                guard previous?.isComplete != false,
                      let hunk = HunkBody(header: String(decoding: line, as: UTF8.self)),
                      hunk.old.lowerBound >= oldEnd, hunk.new.lowerBound >= newEnd,
                      hunk.old.lowerBound - oldEnd == hunk.new.lowerBound - newEnd else { return nil }
                previous = hunk
                hunkCount += 1
            } else if previous?.consume(line) != true {
                return nil
            }
        }
        guard previous?.isComplete == true else { return nil }

        // File identity comes from the provider's file metadata. Placeholder paths keep unusual
        // filenames out of the parser framing, and the caller constructs a fresh read-only diff.
        let parsed = DiffParser.parse(Data(("diff --git a/hosted b/hosted\n" + patch).utf8))
        guard parsed.count == 1, let hunks = parsed.first?.hunks, hunks.count == hunkCount else { return nil }
        return hunks
    }

    private struct HunkBody {
        let old: Range<Int>
        let new: Range<Int>
        private var oldLeft: Int
        private var newLeft: Int
        private var allowsNoNewlineMarker = false

        var isComplete: Bool { oldLeft == 0 && newLeft == 0 }

        init?(header: String) {
            guard let match = header.wholeMatch(
                of: /^@@ -([0-9]+)(?:,([0-9]+))? \+([0-9]+)(?:,([0-9]+))? @@(.*)$/.dotMatchesNewlines()),
                let old = Self.range(start: match.1, count: match.2),
                let new = Self.range(start: match.3, count: match.4),
                !old.isEmpty || !new.isEmpty else { return nil }
            self.old = old
            self.new = new
            oldLeft = old.count
            newLeft = new.count
        }

        private static func range(start: Substring, count: Substring?) -> Range<Int>? {
            guard let start = Int(start), let count = Int(count ?? "1"),
                  count == 0 || start > 0,
                  start <= Int.max - count else { return nil }
            let offset = count == 0 ? start : start - 1
            return offset..<(offset + count)
        }

        mutating func consume(_ line: String.UTF8View.SubSequence) -> Bool {
            switch line.first {
            case UInt8(ascii: " "), nil:
                guard oldLeft > 0, newLeft > 0 else { return false }
                oldLeft -= 1
                newLeft -= 1
            case UInt8(ascii: "-"):
                guard oldLeft > 0 else { return false }
                oldLeft -= 1
            case UInt8(ascii: "+"):
                guard newLeft > 0 else { return false }
                newLeft -= 1
            case UInt8(ascii: "\\"):
                guard allowsNoNewlineMarker, line.elementsEqual("\\ No newline at end of file".utf8) else { return false }
                allowsNoNewlineMarker = false
                return true
            default:
                return false
            }
            allowsNoNewlineMarker = true
            return true
        }
    }
}
