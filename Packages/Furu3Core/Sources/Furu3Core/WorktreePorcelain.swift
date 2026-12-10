import Foundation

/// One entry of `git worktree list --porcelain`.
public struct PorcelainEntry: Sendable, Equatable {
    public var path: String
    public var head: String = ""
    public var branch: String?
    public var isDetached = false
    public var isBare = false
    public var isPrunable = false
    public var isLocked = false

    public init(path: String) { self.path = path }
}

public enum WorktreePorcelain {
    /// Parses porcelain output. Entries are separated by blank lines; a final
    /// entry without a trailing blank line is still included.
    public static func parse(_ output: String) -> [PorcelainEntry] {
        var entries: [PorcelainEntry] = []
        var current: PorcelainEntry?

        func flush() {
            if let c = current { entries.append(c) }
            current = nil
        }

        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("worktree ") {
                flush()
                current = PorcelainEntry(path: String(line.dropFirst("worktree ".count)))
            } else if line.hasPrefix("HEAD ") {
                current?.head = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                current?.branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            } else if line == "detached" {
                current?.isDetached = true
                current?.branch = nil
            } else if line == "bare" {
                current?.isBare = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                current?.isPrunable = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                current?.isLocked = true
            }
        }
        flush()
        return entries
    }
}
