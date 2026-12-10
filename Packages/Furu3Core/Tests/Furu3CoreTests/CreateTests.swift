import Foundation
import Testing
@testable import Furu3Core

@Suite("Create")
struct CreateTests {
    func config(_ t: TempGitRepo, _ key: String) async -> String? {
        await t.runner.gitOptional(["config", "--get", key], in: t.repo)
    }

    @Test func newBranchFromOriginBaseWithUpstreamAndMetadata() async throws {
        let t = try await TempGitRepo()
        let log = EventLog()
        let before = Int(Date().timeIntervalSince1970)

        let r = try await t.manager().create(branch: "feat/new", terminal: .none, onEvent: log.handler)

        let wt = t.worktreePath("feat/new")
        #expect(r.worktreePath == wt.path)
        #expect(r.source == .new(startPoint: "origin/main"))
        #expect(t.exists(wt))
        #expect(try await t.sh(["symbolic-ref", "--short", "HEAD"], in: wt) == "feat/new")
        #expect(try await t.sh(["rev-parse", "HEAD"], in: wt) == (try await t.sh(["rev-parse", "origin/main"])))
        #expect(await config(t, "branch.feat/new.remote") == "origin")
        #expect(await config(t, "branch.feat/new.merge") == "refs/heads/feat/new")
        #expect(await config(t, "branch.feat/new.furu3Base") == "main")
        let ts = Int(await config(t, "branch.feat/new.furu3CreatedAt") ?? "") ?? 0
        #expect(ts >= before && ts <= Int(Date().timeIntervalSince1970))
        #expect(log.events.first == .fetching)
        #expect(log.events.contains(.creatingWorktree(branch: "feat/new", source: .new(startPoint: "origin/main"))))
    }

    @Test func newBranchUsesLatestOriginBaseNotStaleLocal() async throws {
        let t = try await TempGitRepo()
        // Someone else pushes to main; the local origin/main ref is now stale.
        let other = t.url("other")
        try await t.sh(["clone", t.origin.path, other.path], in: t.root)
        let newHead = try await t.commit("upstream work", in: other)
        try await t.sh(["push", "origin", "main"], in: other)

        try await t.create("fresh")
        #expect(try await t.sh(["rev-parse", "HEAD"], in: t.worktreePath("fresh")) == newHead)
    }

    @Test func customBase() async throws {
        let t = try await TempGitRepo()
        try await t.sh(["switch", "-c", "release-1"])
        let relHead = try await t.commit("release", in: t.repo)
        try await t.sh(["push", "-u", "origin", "release-1"])
        try await t.sh(["switch", "main"])

        let r = try await t.create("on-release", base: "release-1")
        #expect(r.source == .new(startPoint: "origin/release-1"))
        #expect(try await t.sh(["rev-parse", "HEAD"], in: t.worktreePath("on-release")) == relHead)
        #expect(await config(t, "branch.on-release.furu3Base") == "release-1")
    }

    @Test func baseFallsBackToLocalWhenOriginLacksIt() async throws {
        let t = try await TempGitRepo()
        try await t.sh(["branch", "local-base"])
        let r = try await t.create("x", base: "local-base")
        #expect(r.source == .new(startPoint: "local-base"))
    }

    @Test func existingLocalBranchIsReusedUnchanged() async throws {
        let t = try await TempGitRepo()
        try await t.sh(["switch", "-c", "existing"])
        let head = try await t.commit("local", in: t.repo)
        try await t.sh(["switch", "main"])

        let r = try await t.create("existing")
        #expect(r.source == .localBranch)
        #expect(try await t.sh(["rev-parse", "HEAD"], in: t.worktreePath("existing")) == head)
        #expect(await config(t, "branch.existing.furu3Base") == nil, "metadata is only recorded for new branches")
    }

    @Test func remoteOnlyBranchIsTrackedAfterFetch() async throws {
        let t = try await TempGitRepo()
        let other = t.url("other")
        try await t.sh(["clone", t.origin.path, other.path], in: t.root)
        try await t.sh(["switch", "-c", "pushed-elsewhere"], in: other)
        let head = try await t.commit("theirs", in: other)
        try await t.sh(["push", "-u", "origin", "pushed-elsewhere"], in: other)

        let r = try await t.create("pushed-elsewhere")
        let wt = t.worktreePath("pushed-elsewhere")
        #expect(r.source == .trackingRemote("origin/pushed-elsewhere"))
        #expect(try await t.sh(["rev-parse", "HEAD"], in: wt) == head)
        #expect(try await t.sh(["rev-parse", "--abbrev-ref", "@{u}"], in: wt) == "origin/pushed-elsewhere")
    }

    @Test func runningAgainReusesTheWorktree() async throws {
        let t = try await TempGitRepo()
        try await t.create("again")
        let log = EventLog()
        let r = try await t.manager().create(branch: "again", terminal: .none, onEvent: log.handler)
        #expect(r.source == .existingWorktree)
        #expect(r.worktreePath == t.worktreePath("again").path)
        #expect(!log.events.contains(.fetching), "reuse doesn't need a fetch")
    }

    @Test func branchHeldAtAnotherPathIsReused() async throws {
        let t = try await TempGitRepo()
        let elsewhere = t.url("elsewhere")
        try await t.sh(["worktree", "add", "-b", "held", elsewhere.path, "main"])

        let r = try await t.create("held")
        #expect(r.source == .existingWorktree)
        #expect(r.worktreePath == elsewhere.path)
        #expect(!t.exists(t.worktreePath("held")))
    }

    @Test func branchCheckedOutInMainRepoFails() async throws {
        let t = try await TempGitRepo()
        let err = await furu3Error { try await t.create("main") }
        #expect(err == .branchCheckedOutInMainRepo(branch: "main", repoPath: t.repo.path, base: "main"))
    }

    @Test func conventionalDirOnOtherBranchFails() async throws {
        let t = try await TempGitRepo()
        try await t.create("a")
        try await t.sh(["switch", "-c", "b"], in: t.worktreePath("a"))
        let err = await furu3Error { try await t.create("a") }
        #expect(err == .directoryOnOtherBranch(path: t.worktreePath("a").path, branch: "b"))
    }

    @Test func conventionalDirInOtherRepoFails() async throws {
        let t = try await TempGitRepo()
        let dir = t.worktreePath("foreign")
        try await t.sh(["init", "-b", "main", dir.path], in: t.root)
        let err = await furu3Error { try await t.create("foreign") }
        #expect(err == .directoryInOtherRepository(path: dir.path))
    }

    @Test func conventionalDirNotGitFails() async throws {
        let t = try await TempGitRepo()
        let dir = t.worktreePath("plain")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let err = await furu3Error { try await t.create("plain") }
        #expect(err == .directoryNotAWorktree(path: dir.path))
    }

    @Test func fetchFailureCreatesNothing() async throws {
        let t = try await TempGitRepo()
        try await t.sh(["remote", "set-url", "origin", t.url("missing.git").path])
        let err = await furu3Error { try await t.create("nofetch") }
        guard case .fetchFailed = err else { Issue.record("got \(String(describing: err))"); return }
        #expect(!t.exists(t.worktreePath("nofetch")))
        #expect(!(await t.branchExists("nofetch")))
    }

    @Test func notARepository() async throws {
        let t = try await TempGitRepo()
        let plain = t.url("not-a-repo")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        // The temp root itself is not inside a repo.
        let err = await furu3Error { try await WorktreeManager.open(at: plain, runner: t.runner) }
        guard case .notARepository = err else { Issue.record("got \(String(describing: err))"); return }
    }

    // MARK: Claude session + terminal

    func writeSession(_ t: TempGitRepo, worktree: URL, id: String, title: String, modified: Date) throws {
        let dir = ClaudeSessionLocator(home: t.home).projectDirectory(forWorktree: worktree.path)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(id).jsonl")
        try """
            {"type":"user","message":"hi"}
            {"type":"custom-title","customTitle":"\(title)"}

            """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }

    @Test func newSessionWhenNoneExists() async throws {
        let t = try await TempGitRepo()
        let r = try await t.create("s")
        #expect(r.claudeSession == .new(name: "s"))
        #expect(r.launch.command == "cd \(ShellQuote.quote(r.worktreePath)) && claude --name s")
    }

    @Test func resumesNewestMatchingSession() async throws {
        let t = try await TempGitRepo()
        try await t.create("s")
        let wt = t.worktreePath("s")
        try writeSession(t, worktree: wt, id: "old", title: "s", modified: Date(timeIntervalSinceNow: -3600))
        try writeSession(t, worktree: wt, id: "new", title: "s", modified: Date(timeIntervalSinceNow: -60))
        try writeSession(t, worktree: wt, id: "newest-other", title: "other", modified: Date())

        let r = try await t.create("s")
        #expect(r.claudeSession == .resume(id: "new"))
        #expect(r.launch.command.hasSuffix("claude --resume new"))
    }

    @Test func launcherGetsCommandTitleAndCwd() async throws {
        let t = try await TempGitRepo()
        let launcher = RecordingLauncher()
        let r = try await t.manager(launcher: launcher).create(branch: "feat/term", terminal: .iterm)

        #expect(launcher.launches == [
            .init(kind: .iterm, command: r.launch.command, title: "feat/term", cwd: r.worktreePath),
        ])
        #expect(r.launch == LaunchOutcome(terminal: .iterm, opened: true, command: r.launch.command))
    }

    @Test func autoResolvesAndFailedLaunchIsReported() async throws {
        let t = try await TempGitRepo()
        let launcher = RecordingLauncher(autoResolvesTo: .ghostty, succeeds: false)
        let r = try await t.manager(launcher: launcher).create(branch: "x", terminal: .auto)
        #expect(launcher.launches.map(\.kind) == [.ghostty])
        #expect(r.launch.terminal == .ghostty)
        #expect(!r.launch.opened)
    }

    @Test func terminalNoneNeverLaunches() async throws {
        let t = try await TempGitRepo()
        let launcher = RecordingLauncher()
        let r = try await t.manager(launcher: launcher).create(branch: "x", terminal: .none)
        #expect(launcher.launches.isEmpty)
        #expect(!r.launch.opened)
    }
}
