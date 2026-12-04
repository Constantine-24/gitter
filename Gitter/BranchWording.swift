enum BranchWording {
    static func headLabel(branch: String?, shortHeadSha: String?) -> String {
        if let branch { return branch }
        if let shortHeadSha { return "detached at \(shortHeadSha)" }
        return "no commits yet"
    }

    static func checkoutLabel(branch: String?, shortHeadSha: String?) -> String {
        guard let branch else { return headLabel(branch: nil, shortHeadSha: shortHeadSha) }
        let name = shortHeadSha == nil ? "\(branch) (no commits yet)" : branch
        return "Checked out: \(name)"
    }

    static func checkoutHelp(_ label: String, blockedReason: String?, tracking: String? = nil) -> String {
        [label, tracking, blockedReason].compactMap { $0 }.joined(separator: "\n")
    }
}
