import Foundation

public enum Furu3Error: Error, LocalizedError, Sendable, Equatable {
    case notARepository(String)
    case directoryOnOtherBranch(path: String, branch: String?)
    case directoryInOtherRepository(path: String)
    case directoryNotAWorktree(path: String)
    case branchCheckedOutInMainRepo(branch: String, repoPath: String, base: String)
    case fetchFailed(String)
    case worktreeNotFound(String)
    case notAWorktreeOfRepository(String)
    case refusingToRemoveMainWorktree(String)
    case removalBlocked([RemovalBlock])
    case noTargets
    case git(args: [String], stderr: String)

    public var errorDescription: String? {
        switch self {
        case .notARepository(let path):
            return "not inside a git repository: \(path)"
        case .directoryOnOtherBranch(let path, let branch):
            return "directory already exists but is checked out to '\(branch ?? "detached HEAD")': \(path)\n"
                + "Remove it first (furu3 remove --path \(ShellQuote.quote(path))), or choose a different name."
        case .directoryInOtherRepository(let path):
            return "directory already exists and belongs to a different repository: \(path)\n"
                + "Move or delete it first, or choose a different name."
        case .directoryNotAWorktree(let path):
            return "directory already exists and is not a git worktree: \(path)\n"
                + "Move or delete it first, or choose a different name."
        case .branchCheckedOutInMainRepo(let branch, let repoPath, let base):
            return "branch '\(branch)' is already checked out at: \(repoPath)\n"
                + "That is the repository furu3 is operating on. Switch it to another branch first:\n"
                + "  git -C \(ShellQuote.quote(repoPath)) switch \(ShellQuote.quote(base))"
        case .fetchFailed(let stderr):
            let detail = stderr.isEmpty ? "" : "\n\(stderr)"
            return "'git fetch origin' failed; not creating the worktree from possibly stale refs.\(detail)"
        case .worktreeNotFound(let what):
            return "worktree not found: \(what)"
        case .notAWorktreeOfRepository(let path):
            return "not a worktree of this repository: \(path)"
        case .refusingToRemoveMainWorktree(let path):
            return "refusing to remove the main worktree: \(path)"
        case .removalBlocked(let blocks):
            var lines = ["Refusing to remove (nothing was removed):"]
            for b in blocks {
                lines.append("  - \(b.target.description): \(b.problems.map(\.description).joined(separator: ", "))")
            }
            lines.append("")
            lines.append("Push/commit your work, or re-run with --force to discard it.")
            return lines.joined(separator: "\n")
        case .noTargets:
            return "nothing to remove; pass at least one branch or --path"
        case .git(let args, let stderr):
            return "git \(args.joined(separator: " ")) failed" + (stderr.isEmpty ? "" : ": \(stderr)")
        }
    }
}
