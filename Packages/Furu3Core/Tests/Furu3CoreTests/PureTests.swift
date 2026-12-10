import Foundation
import Testing
@testable import Furu3Core

@Suite("Porcelain parsing")
struct PorcelainTests {
    @Test func parsesMainBranchDetachedAndPrunable() {
        let out = """
            worktree /r/repo
            HEAD 1111111111111111111111111111111111111111
            branch refs/heads/main

            worktree /r/repo-feat-a
            HEAD 2222222222222222222222222222222222222222
            branch refs/heads/feat/a

            worktree /r/det
            HEAD 3333333333333333333333333333333333333333
            detached

            worktree /r/gone
            HEAD 4444444444444444444444444444444444444444
            branch refs/heads/gone
            prunable gitdir file points to non-existent location

            """
        let e = WorktreePorcelain.parse(out)
        #expect(e.count == 4)
        #expect(e[0].path == "/r/repo")
        #expect(e[0].branch == "main")
        #expect(e[0].head.hasPrefix("1111"))
        #expect(e[1].branch == "feat/a")
        #expect(e[2].branch == nil)
        #expect(e[2].isDetached)
        #expect(e[3].isPrunable)
        #expect(e[3].branch == "gone")
        #expect(!e[0].isPrunable)
    }

    @Test func includesTrailingEntryWithoutBlankLine() {
        let out = "worktree /a\nHEAD abc\nbranch refs/heads/x\n\nworktree /b\nHEAD def\nlocked\nbranch refs/heads/y"
        let e = WorktreePorcelain.parse(out)
        #expect(e.map(\.path) == ["/a", "/b"])
        #expect(e[1].branch == "y")
        #expect(e[1].isLocked)
    }

    @Test func emptyOutput() {
        #expect(WorktreePorcelain.parse("").isEmpty)
    }

    @Test func pathsWithSpaces() {
        let e = WorktreePorcelain.parse("worktree /a b/c d\nHEAD x\nbranch refs/heads/z\n")
        #expect(e.first?.path == "/a b/c d")
    }
}

@Suite("Naming and paths")
struct NamingTests {
    @Test(arguments: [
        ("feature/x", "feature-x"),
        ("MM-1234-fix", "MM-1234-fix"),
        ("a/b/c", "a-b-c"),
    ])
    func directoryName(branch: String, expected: String) {
        #expect(Repository.directoryName(for: branch) == expected)
    }

    @Test func conventionalPathIsSiblingOfRoot() {
        let repo = Repository(root: URL(fileURLWithPath: "/w/myrepo"), commonDir: URL(fileURLWithPath: "/w/myrepo/.git"))
        #expect(repo.conventionalWorktreePath(for: "feature/x").path == "/w/myrepo-feature-x")
    }

    @Test(arguments: [
        ("/w/repo", "."),
        ("/w/repo/.claude/worktrees/x", ".claude/worktrees/x"),
        ("/w/repo-feat", "../repo-feat"),
        ("/Users/me/other/place", "~/other/place"),
        ("/opt/elsewhere", "/opt/elsewhere"),
    ])
    func shorten(path: String, expected: String) {
        #expect(PathUtil.shorten(path, base: "/w/repo", home: "/Users/me") == expected)
    }

    @Test func expand() {
        let base = URL(fileURLWithPath: "/w/repo")
        let home = URL(fileURLWithPath: "/Users/me")
        #expect(PathUtil.expand("~/x", relativeTo: base, home: home).path == "/Users/me/x")
        #expect(PathUtil.expand("/abs", relativeTo: base, home: home).path == "/abs")
        #expect(PathUtil.expand("../sib", relativeTo: base, home: home).standardizedFileURL.path == "/w/sib")
    }
}

@Suite("Shell quoting and Claude command")
struct QuotingTests {
    @Test(arguments: [
        ("simple", "simple"),
        ("feature/x-1", "feature/x-1"),
        ("", "''"),
        ("with space", "'with space'"),
        ("it's", "'it'\\''s'"),
        ("$(rm -rf /)", "'$(rm -rf /)'"),
    ])
    func quote(input: String, expected: String) {
        #expect(ShellQuote.quote(input) == expected)
    }

    @Test func newSessionCommand() {
        let s = ClaudeSession.new(name: "feat/x")
        #expect(s.shellCommand(worktreePath: "/w/repo feat") == "cd '/w/repo feat' && claude --name feat/x")
    }

    @Test func resumeSessionCommand() {
        let s = ClaudeSession.resume(id: "abc-123")
        #expect(s.shellCommand(worktreePath: "/w/r") == "cd /w/r && claude --resume abc-123")
    }

    @Test func quotedBranchSurvivesShell() async throws {
        let name = "we'ird $name"
        let cmd = "printf %s " + ShellQuote.quote(name)
        let out = try await CommandRunner().run("sh", ["-c", cmd])
        #expect(out.stdout == name)
    }
}

@Suite("Terminal detection")
struct TerminalDetectTests {
    @Test func cmuxWinsWhenAvailable() {
        let env = ["CMUX_WORKSPACE_ID": "ws1", "TERM_PROGRAM": "ghostty"]
        #expect(TerminalKind.detect(environment: env, cmuxAvailable: true) == .cmux)
        #expect(TerminalKind.detect(environment: env, cmuxAvailable: false) == .ghostty)
    }

    @Test func emptyCmuxWorkspaceIgnored() {
        #expect(TerminalKind.detect(environment: ["CMUX_WORKSPACE_ID": "", "TERM_PROGRAM": "iTerm.app"], cmuxAvailable: true) == .iterm)
    }

    @Test(arguments: [
        ("ghostty", TerminalKind.ghostty),
        ("iTerm.app", .iterm),
        ("Apple_Terminal", .terminal),
        ("vscode", .none),
    ])
    func termProgram(value: String, expected: TerminalKind) {
        #expect(TerminalKind.detect(environment: ["TERM_PROGRAM": value], cmuxAvailable: false) == expected)
    }

    @Test func noEnv() {
        #expect(TerminalKind.detect(environment: [:], cmuxAvailable: true) == .none)
    }
}

@Suite("Table rendering")
struct TableTests {
    @Test func rendersAlignedBoxTable() {
        let out = TableRenderer.render(headers: ["A", "Long"], rows: [["xyz", "1"], ["", "22"]])
        #expect(out == """
            ┌─────┬──────┐
            │ A   │ Long │
            ├─────┼──────┤
            │ xyz │ 1    │
            │     │ 22   │
            └─────┴──────┘
            """)
    }

    @Test func worktreeRows() {
        let utc = TimeZone(identifier: "UTC")!
        let wts = [
            Worktree(path: "/w/repo", head: "abc", branch: "main", isMain: true, isPrunable: false,
                     upstream: "origin/main", base: nil, createdAt: Date(timeIntervalSince1970: 0)),
            Worktree(path: "/w/repo-x", head: "def", branch: "y", isMain: false, isPrunable: false, nameMismatch: true),
            Worktree(path: "/w/det", head: "123", branch: nil, isMain: false, isPrunable: false),
        ]
        let rows = WorktreeTable.rows(wts, base: "/w/repo", home: "/Users/me", timeZone: utc)
        #expect(rows[0] == ["main", "-", "origin/main", "01-01-70 00:00", "."])
        #expect(rows[1] == ["! y", "-", "-", "-", "../repo-x"])
        #expect(rows[2][0] == "(detached)")
    }
}

@Suite("Errors")
struct ErrorTests {
    @Test func removalBlockedMessageListsEveryTarget() {
        let e = Furu3Error.removalBlocked([
            RemovalBlock(target: .branch("a"), problems: [.uncommittedChanges, .ahead(count: 2, upstream: "origin/a")]),
            RemovalBlock(target: .path("../x"), problems: [.unreachableDetachedHead(sha: "0123456789abcdef")]),
        ])
        let msg = e.localizedDescription
        #expect(msg.contains("nothing was removed"))
        #expect(msg.contains("a: uncommitted changes in the worktree, branch is 2 commit(s) ahead of origin/a"))
        #expect(msg.contains("../x: detached HEAD 01234567 is not on any local or remote branch"))
        #expect(msg.contains("--force"))
    }
}
