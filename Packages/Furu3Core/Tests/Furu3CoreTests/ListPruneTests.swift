import Foundation
import Testing
@testable import Furu3Core

@Suite("List")
struct ListTests {
    @Test func reportsMetadataForFuru3Branches() async throws {
        let t = try await TempGitRepo()
        try await t.create("feat/a")
        let wt = t.worktreePath("feat/a")
        try await t.commit("x", in: wt)
        try await t.sh(["push", "-u", "origin", "feat/a"], in: wt)

        let list = try await t.manager().list()
        let a = try #require(list.first { $0.branch == "feat/a" })
        #expect(a.path == wt.path)
        #expect(a.base == "main")
        #expect(a.upstream == "origin/feat/a")
        #expect(a.createdAt != nil)
        #expect(!a.isMain)
        #expect(!a.nameMismatch)
        #expect(a.head.count == 40)

        let main = try #require(list.first { $0.isMain })
        #expect(main.branch == "main")
        #expect(main.path == t.repo.path)
    }

    @Test func readsLegacyMwsKeys() async throws {
        let t = try await TempGitRepo()
        let wt = t.worktreePath("legacy")
        try await t.sh(["worktree", "add", "-b", "legacy", wt.path, "main"])
        try await t.sh(["config", "branch.legacy.mwsBase", "release-9"])
        try await t.sh(["config", "branch.legacy.mwsCreatedAt", "1000"])

        let l = try #require(try await t.manager().list().first { $0.branch == "legacy" })
        #expect(l.base == "release-9")
        #expect(l.createdAt == Date(timeIntervalSince1970: 1000))
    }

    @Test func furu3KeysWinOverLegacy() async throws {
        let t = try await TempGitRepo()
        let wt = t.worktreePath("both")
        try await t.sh(["worktree", "add", "-b", "both", wt.path, "main"])
        try await t.sh(["config", "branch.both.mwsBase", "old"])
        try await t.sh(["config", "branch.both.furu3Base", "new"])
        let l = try #require(try await t.manager().list().first { $0.branch == "both" })
        #expect(l.base == "new")
    }

    @Test func fallsBackToReflogForPlainGitBranches() async throws {
        let t = try await TempGitRepo()
        let wt = t.worktreePath("plain")
        try await t.sh(["worktree", "add", "-b", "plain", wt.path, "origin/main"])

        let p = try #require(try await t.manager().list().first { $0.branch == "plain" })
        #expect(p.base == "origin/main")
        #expect(p.createdAt != nil)
        #expect(p.upstream == "origin/main", "worktree add -b from a remote ref sets up tracking")
    }

    @Test func flagsNameMismatchAndDetached() async throws {
        let t = try await TempGitRepo()
        try await t.create("orig")
        try await t.sh(["switch", "-c", "renamed"], in: t.worktreePath("orig"))
        try await t.sh(["worktree", "add", "--detach", t.url("det").path, "main"])

        let list = try await t.manager().list()
        #expect(list.first { $0.branch == "renamed" }?.nameMismatch == true)
        let det = try #require(list.first { $0.path == t.url("det").path })
        #expect(det.isDetached)
        #expect(det.base == nil && det.createdAt == nil)
        #expect(list.first { $0.isMain }?.nameMismatch == false)
    }

    @Test func sortedByCreatedAtWithUnknownLast() async throws {
        let t = try await TempGitRepo()
        for (name, ts) in [("late", "3000"), ("early", "1000"), ("mid", "2000")] {
            let wt = t.worktreePath(name)
            try await t.sh(["worktree", "add", "-b", name, wt.path, "main"])
            try await t.sh(["config", "branch.\(name).furu3CreatedAt", ts])
        }
        try await t.sh(["worktree", "add", "--detach", t.url("det").path, "main"])

        let list = try await t.manager().list()
        let named = list.compactMap(\.branch).filter { ["late", "early", "mid"].contains($0) }
        #expect(named == ["early", "mid", "late"])
        #expect(list.last?.isDetached == true)
    }

    @Test func jsonRoundTrips() async throws {
        let t = try await TempGitRepo()
        try await t.create("j")
        let list = try await t.manager().list()
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode([Worktree].self, from: enc.encode(list))
        #expect(back.map(\.path) == list.map(\.path))
        #expect(back.map(\.branch) == list.map(\.branch))
    }
}

@Suite("Prune")
struct PruneTests {
    @Test func dryRunReportsButChangesNothing() async throws {
        let t = try await TempGitRepo()
        try await t.create("orphan")
        try FileManager.default.removeItem(at: t.worktreePath("orphan"))

        let r = try await t.manager().prune(dryRun: true)

        #expect(r.orphanedBranches == ["orphan"])
        #expect(r.deletedBranches.isEmpty)
        #expect(r.dryRun)
        #expect(await t.branchExists("orphan"))
        #expect(try await t.manager().list().contains { $0.branch == "orphan" && $0.isPrunable })
    }

    @Test func prunesMetadataAndDeletesOrphanBranchOnly() async throws {
        let t = try await TempGitRepo()
        try await t.create("orphan")
        try await t.create("healthy")
        try await t.sh(["branch", "unrelated"])
        try FileManager.default.removeItem(at: t.worktreePath("orphan"))
        let log = EventLog()

        let r = try await t.manager().prune(onEvent: log.handler)

        #expect(r.orphanedBranches == ["orphan"])
        #expect(r.deletedBranches == ["orphan"])
        #expect(!(await t.branchExists("orphan")))
        #expect(await t.branchExists("healthy"))
        #expect(await t.branchExists("unrelated"))
        #expect(t.exists(t.worktreePath("healthy")))
        let list = try await t.manager().list()
        #expect(!list.contains { $0.branch == "orphan" })
        #expect(log.events.contains(.deletingOrphan("orphan")))
    }

    @Test func nothingToPrune() async throws {
        let t = try await TempGitRepo()
        try await t.create("fine")
        let r = try await t.manager().prune()
        #expect(r.orphanedBranches.isEmpty)
        #expect(await t.branchExists("fine"))
    }
}
