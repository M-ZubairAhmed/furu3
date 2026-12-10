import Foundation

/// Progress reported by long-running operations. The CLI prints these; a UI can
/// drive state from them.
public enum Furu3Event: Sendable, Equatable {
    case fetching
    case reusingWorktree(branch: String, path: String)
    case creatingWorktree(branch: String, source: BranchSource)
    case launchingTerminal(TerminalKind)
    case removing(index: Int, total: Int, path: String)
    case removalFailed(target: RemovalTarget, message: String)
    case deletingBranch(String)
    case branchAlreadyGone(String)
    case pruning
    case deletingOrphan(String)
}

public typealias Furu3EventHandler = @Sendable (Furu3Event) -> Void
