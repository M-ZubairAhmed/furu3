import Foundation

/// A worktree of the repository, enriched with the metadata `list` shows.
public struct Worktree: Sendable, Codable, Identifiable, Equatable {
    public var id: String { path }

    /// Absolute path as git reports it.
    public var path: String
    /// Full HEAD commit SHA (empty for a bare/unborn entry).
    public var head: String
    /// Checked-out branch, or nil when detached.
    public var branch: String?
    /// True for the repository's main worktree (the first porcelain entry).
    public var isMain: Bool
    /// True when git considers the entry prunable (e.g. its directory is gone).
    public var isPrunable: Bool
    /// Upstream ref, e.g. `origin/feature-x`, if one resolves.
    public var upstream: String?
    /// Branch this one was created from, if known.
    public var base: String?
    /// When the branch was created, if known.
    public var createdAt: Date?
    /// True when the directory name doesn't match `<repo>-<branch>`, e.g. after a
    /// `git checkout` inside the worktree orphaned its original branch.
    public var nameMismatch: Bool

    public var isDetached: Bool { branch == nil }
    public var shortHead: String { String(head.prefix(7)) }

    public init(
        path: String, head: String, branch: String?, isMain: Bool, isPrunable: Bool,
        upstream: String? = nil, base: String? = nil, createdAt: Date? = nil, nameMismatch: Bool = false
    ) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isMain = isMain
        self.isPrunable = isPrunable
        self.upstream = upstream
        self.base = base
        self.createdAt = createdAt
        self.nameMismatch = nameMismatch
    }
}

/// Where the branch for a created worktree came from.
public enum BranchSource: Sendable, Codable, Equatable, CustomStringConvertible {
    case existingWorktree
    case localBranch
    case trackingRemote(String)
    case new(startPoint: String)

    public var description: String {
        switch self {
        case .existingWorktree: return "existing worktree"
        case .localBranch: return "existing local branch"
        case .trackingRemote(let ref): return "tracking \(ref)"
        case .new(let start): return "new, based on \(start)"
        }
    }
}

/// How `create` will start Claude in the worktree.
public enum ClaudeSession: Sendable, Codable, Equatable {
    /// Resume a prior session tagged with the branch name.
    case resume(id: String)
    /// Start a new session named after the branch.
    case new(name: String)

    /// The arguments passed to `claude`.
    public var arguments: [String] {
        switch self {
        case .resume(let id): return ["--resume", id]
        case .new(let name): return ["--name", name]
        }
    }

    /// `cd <worktree> && claude …`, shell-quoted.
    public func shellCommand(worktreePath: String) -> String {
        "cd \(ShellQuote.quote(worktreePath)) && claude "
            + arguments.map(ShellQuote.quote).joined(separator: " ")
    }
}

public struct LaunchOutcome: Sendable, Codable, Equatable {
    /// The terminal that was targeted (never `.auto`).
    public var terminal: TerminalKind
    public var opened: Bool
    /// The command to run by hand when `opened` is false.
    public var command: String
}

public struct CreateResult: Sendable, Codable, Equatable {
    public var worktreePath: String
    public var branch: String
    public var source: BranchSource
    public var claudeSession: ClaudeSession
    public var launch: LaunchOutcome
}

public enum RemovalTarget: Sendable, Codable, Hashable, CustomStringConvertible {
    case branch(String)
    case path(String)

    public var description: String {
        switch self {
        case .branch(let b): return b
        case .path(let p): return p
        }
    }
}

public enum RemovalProblem: Sendable, Codable, Equatable, CustomStringConvertible {
    case uncommittedChanges
    case ahead(count: Int, upstream: String)
    /// The branch has no upstream and has commits no remote-tracking ref contains.
    case unpushedCommits(count: Int)
    /// A detached HEAD that no local or remote branch contains.
    case unreachableDetachedHead(sha: String)

    public var description: String {
        switch self {
        case .uncommittedChanges:
            return "uncommitted changes in the worktree"
        case .ahead(let n, let upstream):
            return "branch is \(n) commit(s) ahead of \(upstream)"
        case .unpushedCommits(let n):
            return "branch has \(n) commit(s) not on any remote and no upstream"
        case .unreachableDetachedHead(let sha):
            return "detached HEAD \(sha.prefix(8)) is not on any local or remote branch"
        }
    }
}

public struct RemovalBlock: Sendable, Codable, Equatable {
    public var target: RemovalTarget
    public var problems: [RemovalProblem]
}

/// A removal target resolved to a concrete worktree.
public struct ResolvedTarget: Sendable, Equatable {
    public var target: RemovalTarget
    /// Absolute worktree path.
    public var path: String
    /// Branch checked out there, or nil when detached.
    public var branch: String?
}

public struct RemoveReport: Sendable, Codable, Equatable {
    public struct Failure: Sendable, Codable, Equatable {
        public var target: RemovalTarget
        public var message: String
    }

    public var removed: [RemovalTarget]
    public var failed: [Failure]

    public var total: Int { removed.count + failed.count }
}

public struct PruneReport: Sendable, Codable, Equatable {
    /// Branches whose worktree directory no longer exists.
    public var orphanedBranches: [String]
    /// Branches actually deleted (empty on a dry run).
    public var deletedBranches: [String]
    public var dryRun: Bool
    /// Output of `git worktree prune -v` (or `-n -v` on a dry run).
    public var pruneOutput: String
}
