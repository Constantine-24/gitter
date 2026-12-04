import Testing

@testable import Gitter

struct BranchWordingTests {
    @Test func checkoutNamesTheAttachedBranchBeforeAndAfterItsFirstCommit() {
        #expect(BranchWording.checkoutLabel(branch: "main", shortHeadSha: "c520979") == "Checked out: main")
        #expect(BranchWording.checkoutLabel(branch: "main", shortHeadSha: nil) == "Checked out: main (no commits yet)")
    }

    @Test func checkoutRetainsTheDetachedAndMissingHeadLabels() {
        #expect(BranchWording.checkoutLabel(branch: nil, shortHeadSha: "c520979") == "detached at c520979")
        #expect(BranchWording.checkoutLabel(branch: nil, shortHeadSha: nil) == "no commits yet")
    }

    @Test func checkoutHelpKeepsTheWholeRefWhenSwitchingIsBlocked() {
        let branch = "feature/" + String(repeating: "route-cache-", count: 10) + "update"
        let label = BranchWording.checkoutLabel(branch: branch, shortHeadSha: "c520979")
        let reason = "Finish the merge before switching branches."

        #expect(label == "Checked out: \(branch)")
        #expect(BranchWording.checkoutHelp(label, blockedReason: nil) == label)
        #expect(BranchWording.checkoutHelp(label, blockedReason: reason) == "Checked out: \(branch)\n\(reason)")
        let tracking = "1 commit ahead of \(branch) — compared with a local branch, not a remote"
        #expect(BranchWording.checkoutHelp(label, blockedReason: reason, tracking: tracking) == "\(label)\n\(tracking)\n\(reason)")
    }
}
