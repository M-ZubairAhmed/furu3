import Foundation
import Testing
@testable import Furu3Core

/// The destructive path. Every "blocked" test also asserts the worktree and branch survived.
@Suite("Removal safety")
struct RemoveTests {
    /// Creates `branch` via furu3, commits once and pushes it so it's in sync with origin.
    func pushedWorktree(_ t: TempGitRepo, _ branch: String) async throws -> URL {
        try await t.create(branch)
        let wt = t.worktreePath(branch)
        try await t.commit("work on \(branch)", in: wt)
        try await t.sh(["push", "-u", "origin", branch], in: wt)
        return wt
    }

    @Test func cleanPushedWorktreeIsRemovedWithItsBranch() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "feat/clean")
        let log = EventLog()

        let report = try await t.manager().remove([.branch("feat/clean")], onEvent: log.handler)

        #expect(report.removed == [.branch("feat/clean")])
        #expect(report.failed.isEmpty)
        #expect(!t.exists(wt))
        #expect(!(await t.branchExists("feat/clean")))
        #expect(log.events.contains(.deletingBranch("feat/clean")))
    }

    @Test func freshBranchWithNoCommitsIsRemovable() async throws {
        let t = try await TempGitRepo()
        try await t.create("fresh")
        _ = try await t.manager().remove([.branch("fresh")])
        #expect(!t.exists(t.worktreePath("fresh")))
        #expect(!(await t.branchExists("fresh")))
    }

    @Test(arguments: [false, true])
    func uncommittedChangesBlock(tracked: Bool) async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "dirty")
        try await t.makeDirty(wt, tracked: tracked)

        let err = await furu3Error { try await t.manager().remove([.branch("dirty")]) }

        #expect(err == .removalBlocked([RemovalBlock(target: .branch("dirty"), problems: [.uncommittedChanges])]))
        #expect(t.exists(wt))
        #expect(await t.branchExists("dirty"))
    }

    @Test func commitsAheadOfUpstreamBlock() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "ahead")
        try await t.commit("not pushed", in: wt)

        let err = await furu3Error { try await t.manager().remove([.branch("ahead")]) }

        #expect(err == .removalBlocked([
            RemovalBlock(target: .branch("ahead"), problems: [.ahead(count: 1, upstream: "origin/ahead")]),
        ]))
        #expect(t.exists(wt))
        #expect(await t.branchExists("ahead"))
    }

    @Test func dirtyAndAheadReportsBoth() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "both")
        try await t.commit("not pushed", in: wt)
        try await t.makeDirty(wt)

        let err = await furu3Error { try await t.manager().remove([.branch("both")]) }
        guard case .removalBlocked(let blocks) = err else { Issue.record("wrong error \(String(describing: err))"); return }
        #expect(blocks.first?.problems == [.uncommittedChanges, .ahead(count: 1, upstream: "origin/both")])
    }

    /// mws.sh let this through: a never-pushed branch has no resolvable upstream, so the
    /// ahead check was skipped and `branch -D` silently dropped the commits.
    @Test func neverPushedCommitsBlock() async throws {
        let t = try await TempGitRepo()
        try await t.create("local-only")
        let wt = t.worktreePath("local-only")
        try await t.commit("one", in: wt)
        try await t.commit("two", in: wt)

        let err = await furu3Error { try await t.manager().remove([.branch("local-only")]) }

        #expect(err == .removalBlocked([
            RemovalBlock(target: .branch("local-only"), problems: [.unpushedCommits(count: 2)]),
        ]))
        #expect(t.exists(wt))
        #expect(await t.branchExists("local-only"))
    }

    @Test func upstreamDeletedOnRemoteStillProtectsUnmergedCommits() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "gone-upstream")
        try await t.sh(["push", "origin", "--delete", "gone-upstream"], in: wt)
        try await t.sh(["fetch", "--prune", "origin"], in: wt)

        let err = await furu3Error { try await t.manager().remove([.branch("gone-upstream")]) }
        #expect(err == .removalBlocked([
            RemovalBlock(target: .branch("gone-upstream"), problems: [.unpushedCommits(count: 1)]),
        ]))
        #expect(await t.branchExists("gone-upstream"))
    }

    /// GitHub squash-merge: commits land on main as one new commit, the PR branch is deleted
    /// on the remote and pruned locally. The original commits are on no ref, but the work is safe.
    @Test func squashMergedBranchWithDeletedUpstreamIsRemovable() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "pr")
        try await t.commit("second", in: wt)
        try await t.sh(["push"], in: wt)
        try await t.sh(["merge", "--squash", "origin/pr"])
        try await t.sh(["commit", "-q", "-m", "Squashed PR"])
        try await t.sh(["push", "origin", "main"])
        try await t.sh(["push", "origin", "--delete", "pr"])
        try await t.sh(["fetch", "--prune", "origin"])

        _ = try await t.manager().remove([.branch("pr")])
        #expect(!t.exists(wt))
        #expect(!(await t.branchExists("pr")))
    }

    @Test func squashMergedButWithLaterLocalCommitsStillBlocks() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "pr")
        try await t.sh(["merge", "--squash", "origin/pr"])
        try await t.sh(["commit", "-q", "-m", "Squashed PR"])
        try await t.sh(["push", "origin", "main"])
        try await t.sh(["push", "origin", "--delete", "pr"])
        try await t.sh(["fetch", "--prune", "origin"])
        try await t.commit("follow-up never pushed", in: wt)

        let err = await furu3Error { try await t.manager().remove([.branch("pr")]) }
        guard case .removalBlocked = err else { Issue.record("got \(String(describing: err))"); return }
        #expect(await t.branchExists("pr"))
    }

    @Test func squashMergedButStillDirtyBlocks() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "pr")
        try await t.sh(["merge", "--squash", "origin/pr"])
        try await t.sh(["commit", "-q", "-m", "Squashed PR"])
        try await t.sh(["push", "origin", "main"])
        try await t.sh(["push", "origin", "--delete", "pr"])
        try await t.sh(["fetch", "--prune", "origin"])
        try await t.makeDirty(wt)

        let err = await furu3Error { try await t.manager().remove([.branch("pr")]) }
        #expect(err == .removalBlocked([RemovalBlock(target: .branch("pr"), problems: [.uncommittedChanges])]))
    }

    @Test func unpushedCommitsContainedInAnotherLocalBranchAreSafe() async throws {
        let t = try await TempGitRepo()
        try await t.create("merged")
        let wt = t.worktreePath("merged")
        try await t.commit("work", in: wt)
        try await t.sh(["merge", "--ff-only", "merged"], in: t.repo)

        _ = try await t.manager().remove([.branch("merged")])
        #expect(!t.exists(wt))
        #expect(!(await t.branchExists("merged")))
    }

    @Test func multiTargetIsAtomicWhenAnyIsBlocked() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        let b = try await pushedWorktree(t, "b")
        let c = try await pushedWorktree(t, "c")
        try await t.makeDirty(b)

        let err = await furu3Error { try await t.manager().remove([.branch("a"), .branch("b"), .branch("c")]) }

        #expect(err == .removalBlocked([RemovalBlock(target: .branch("b"), problems: [.uncommittedChanges])]))
        for (name, dir) in [("a", a), ("b", b), ("c", c)] {
            #expect(t.exists(dir), "\(name) worktree must survive")
            #expect(await t.branchExists(name), "\(name) branch must survive")
        }
    }

    @Test func multiTargetReportsEveryBlockedTarget() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        let b = try await pushedWorktree(t, "b")
        try await t.makeDirty(a)
        try await t.commit("ahead", in: b)

        let err = await furu3Error { try await t.manager().remove([.branch("a"), .branch("b")]) }
        guard case .removalBlocked(let blocks) = err else { Issue.record("wrong error"); return }
        #expect(blocks.map(\.target) == [.branch("a"), .branch("b")])
    }

    @Test func multiTargetAllSafeRemovesAll() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        let b = try await pushedWorktree(t, "b")
        let log = EventLog()

        let report = try await t.manager().remove([.branch("a"), .branch("b")], onEvent: log.handler)

        #expect(report.removed.count == 2)
        #expect(!t.exists(a) && !t.exists(b))
        let removing = log.events.compactMap { e -> Int? in
            if case .removing(let i, let total, _) = e, total == 2 { return i } else { return nil }
        }
        #expect(removing == [1, 2])
    }

    @Test func forceDiscardsDirtyAndAheadWork() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        try await t.makeDirty(a, tracked: true)
        try await t.create("b")
        try await t.commit("never pushed", in: t.worktreePath("b"))

        let report = try await t.manager().remove([.branch("a"), .branch("b")], force: true)

        #expect(report.removed == [.branch("a"), .branch("b")])
        #expect(!t.exists(a))
        #expect(!(await t.branchExists("a")))
        #expect(!(await t.branchExists("b")))
    }

    @Test func forceContinuesPastFailure() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        let b = try await pushedWorktree(t, "b")
        let c = try await pushedWorktree(t, "c")
        // A locked worktree needs `--force --force`; a single --force fails.
        try await t.sh(["worktree", "lock", b.path])
        let log = EventLog()

        let report = try await t.manager().remove([.branch("a"), .branch("b"), .branch("c")], force: true, onEvent: log.handler)

        #expect(report.removed == [.branch("a"), .branch("c")])
        #expect(report.failed.map(\.target) == [.branch("b")])
        #expect(!t.exists(a) && !t.exists(c))
        #expect(t.exists(b))
        #expect(await t.branchExists("b"), "branch of a failed removal must not be deleted")
        #expect(log.events.contains { if case .removalFailed(.branch("b"), _) = $0 { true } else { false } })
    }

    @Test func detachedReachableHeadIsRemovedWithoutDeletingABranch() async throws {
        let t = try await TempGitRepo()
        let det = t.url("det")
        try await t.sh(["worktree", "add", "--detach", det.path, "main"])

        let report = try await t.manager().remove([.path(det.path)])

        #expect(report.removed == [.path(det.path)])
        #expect(!t.exists(det))
        #expect(await t.branchExists("main"))
    }

    @Test func detachedUnreachableHeadBlocks() async throws {
        let t = try await TempGitRepo()
        let det = t.url("det")
        try await t.sh(["worktree", "add", "--detach", det.path, "main"])
        let sha = try await t.commit("orphan", in: det)

        let err = await furu3Error { try await t.manager().remove([.path(det.path)]) }

        #expect(err == .removalBlocked([RemovalBlock(target: .path(det.path), problems: [.unreachableDetachedHead(sha: sha)])]))
        #expect(t.exists(det))
    }

    @Test func detachedHeadOnRemoteOnlyBranchIsSafe() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "pushed")
        try await t.sh(["switch", "--detach", "HEAD"], in: wt)
        try await t.sh(["branch", "-D", "pushed"])

        _ = try await t.manager().remove([.path(wt.path)])
        #expect(!t.exists(wt))
    }

    @Test func mainWorktreeIsRefusedByBranchAndPath() async throws {
        let t = try await TempGitRepo()
        let m = try await t.manager()

        #expect(await furu3Error { try await m.remove([.branch("main")]) } == .refusingToRemoveMainWorktree(t.repo.path))
        #expect(await furu3Error { try await m.remove([.path(".")]) } == .refusingToRemoveMainWorktree(t.repo.path))
        #expect(await furu3Error { try await m.remove([.path(t.repo.path)], force: true) } == .refusingToRemoveMainWorktree(t.repo.path))
        #expect(t.exists(t.repo))
    }

    @Test func mainWorktreeInListAbortsEverything() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        let err = await furu3Error { try await t.manager().remove([.branch("a"), .branch("main")], force: true) }
        #expect(err == .refusingToRemoveMainWorktree(t.repo.path))
        #expect(t.exists(a))
    }

    @Test func unknownBranchOrPathChangesNothing() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        let m = try await t.manager()

        let e1 = await furu3Error { try await m.remove([.branch("a"), .branch("nope")], force: true) }
        guard case .worktreeNotFound = e1 else { Issue.record("got \(String(describing: e1))"); return }

        let e2 = await furu3Error { try await m.remove([.path("../does-not-exist")]) }
        guard case .worktreeNotFound = e2 else { Issue.record("got \(String(describing: e2))"); return }

        #expect(t.exists(a))
        #expect(await t.branchExists("a"))
    }

    @Test func plainDirectoryIsNotAWorktree() async throws {
        let t = try await TempGitRepo()
        let plain = t.url("plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let err = await furu3Error { try await t.manager().remove([.path(plain.path)], force: true) }
        #expect(err == .notAWorktreeOfRepository(plain.path))
        #expect(t.exists(plain))
    }

    @Test func branchNotCheckedOutAnywhereIsNotFound() async throws {
        let t = try await TempGitRepo()
        try await t.sh(["branch", "loose"])
        let err = await furu3Error { try await t.manager().remove([.branch("loose")], force: true) }
        guard case .worktreeNotFound = err else { Issue.record("got \(String(describing: err))"); return }
        #expect(await t.branchExists("loose"))
    }

    @Test(arguments: ["absolute", "relative", "tilde"])
    func pathFormsResolveToTheSameWorktree(form: String) async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "p")
        let given: String = switch form {
        case "absolute": wt.path
        case "relative": "../repo-p"
        default: "~/repo-p" // home = test root below
        }

        let report = try await t.manager(home: t.root).remove([.path(given)])

        #expect(report.removed == [.path(given)])
        #expect(!t.exists(wt))
        #expect(!(await t.branchExists("p")), "removing by path deletes the checked-out branch")
    }

    @Test func branchAndPathForSameWorktreeAreDeduplicated() async throws {
        let t = try await TempGitRepo()
        let wt = try await pushedWorktree(t, "dup")
        let report = try await t.manager().remove([.branch("dup"), .path(wt.path)])
        #expect(report.removed == [.branch("dup")])
        #expect(report.failed.isEmpty)
    }

    @Test func worktreeAtNonConventionalPathIsFoundByBranch() async throws {
        let t = try await TempGitRepo()
        let odd = t.url("somewhere/else")
        try await t.sh(["worktree", "add", "-b", "odd", odd.path, "main"])
        _ = try await t.manager().remove([.branch("odd")])
        #expect(!t.exists(odd))
        #expect(!(await t.branchExists("odd")))
    }

    @Test func emptyTargetsThrow() async throws {
        let t = try await TempGitRepo()
        #expect(await furu3Error { try await t.manager().remove([]) } == .noTargets)
    }

    @Test func removingFromInsideALinkedWorktreeWorks() async throws {
        let t = try await TempGitRepo()
        let a = try await pushedWorktree(t, "a")
        let m = try await WorktreeManager.open(at: a, runner: t.runner, launcher: RecordingLauncher(), home: t.home)
        _ = try await m.remove([.branch("a")])
        #expect(!t.exists(a))
        #expect(!(await t.branchExists("a")))
    }
}
