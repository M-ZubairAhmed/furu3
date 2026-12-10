import Foundation
import Synchronization
import Testing
@testable import Furu3Core

/// Git environment isolated from the developer's own config (hooks, signing, aliases…).
let isolatedGitEnv: [String: String] = [
    "GIT_CONFIG_GLOBAL": "/dev/null",
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_AUTHOR_NAME": "furu3 test",
    "GIT_AUTHOR_EMAIL": "test@example.invalid",
    "GIT_COMMITTER_NAME": "furu3 test",
    "GIT_COMMITTER_EMAIL": "test@example.invalid",
]

/// A throwaway layout per test:
///
///     <root>/origin.git   bare remote
///     <root>/repo         clone with `main` pushed
///     <root>/home         fake $HOME for Claude session lookup
///
/// Worktrees created by furu3 land next to `repo` as `<root>/repo-<branch>`.
final class TempGitRepo: @unchecked Sendable {
    let root: URL
    let origin: URL
    let repo: URL
    let home: URL
    let runner = CommandRunner(environment: isolatedGitEnv)

    init() async throws {
        let base = PathUtil.resolved(FileManager.default.temporaryDirectory)
        root = base.appendingPathComponent("furu3-tests-\(UUID().uuidString)")
        origin = root.appendingPathComponent("origin.git")
        repo = root.appendingPathComponent("repo")
        home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        try await sh(["init", "--bare", "-b", "main", origin.path], in: root)
        try await sh(["clone", origin.path, repo.path], in: root)
        try await sh(["switch", "-c", "main"], in: repo)
        try await commit("initial", in: repo)
        try await sh(["push", "-u", "origin", "main"], in: repo)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    /// Runs git, returns trimmed stdout, throws on failure.
    @discardableResult
    func sh(_ args: [String], in dir: URL? = nil) async throws -> String {
        try await runner.git(args, in: dir ?? repo).trimmed
    }

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    /// Writes a unique file and commits it.
    @discardableResult
    func commit(_ message: String, in dir: URL) async throws -> String {
        let file = dir.appendingPathComponent("file-\(UUID().uuidString).txt")
        try message.write(to: file, atomically: true, encoding: .utf8)
        try await sh(["add", "-A"], in: dir)
        try await sh(["commit", "-q", "-m", message], in: dir)
        return try await sh(["rev-parse", "HEAD"], in: dir)
    }

    func makeDirty(_ dir: URL, tracked: Bool = false) async throws {
        if tracked {
            let files = try await sh(["ls-files"], in: dir).split(separator: "\n")
            let f = dir.appendingPathComponent(String(files.first!))
            try "changed".write(to: f, atomically: true, encoding: .utf8)
        } else {
            try "untracked".write(to: dir.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        }
    }

    func branchExists(_ name: String) async -> Bool {
        await runner.gitSucceeds(["show-ref", "--verify", "--quiet", "refs/heads/\(name)"], in: repo)
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func manager(launcher: RecordingLauncher = RecordingLauncher(), home: URL? = nil) async throws -> WorktreeManager {
        try await WorktreeManager.open(at: repo, runner: runner, launcher: launcher, home: home ?? self.home)
    }

    /// Worktree path furu3 uses for `branch`.
    func worktreePath(_ branch: String) -> URL {
        root.appendingPathComponent("repo-\(Repository.directoryName(for: branch))")
    }

    /// Creates a worktree through furu3 with no terminal.
    @discardableResult
    func create(_ branch: String, base: String = "main") async throws -> CreateResult {
        try await manager().create(branch: branch, base: base, terminal: .none)
    }
}

/// Records terminal launches instead of opening anything.
final class RecordingLauncher: TerminalLaunching {
    struct Launch: Equatable, Sendable {
        var kind: TerminalKind
        var command: String
        var title: String
        var cwd: String
    }

    let autoResolvesTo: TerminalKind
    let succeeds: Bool
    private let state = Mutex<[Launch]>([])

    init(autoResolvesTo: TerminalKind = .none, succeeds: Bool = true) {
        self.autoResolvesTo = autoResolvesTo
        self.succeeds = succeeds
    }

    var launches: [Launch] { state.withLock { $0 } }

    func resolve(_ kind: TerminalKind) async -> TerminalKind {
        kind == .auto ? autoResolvesTo : kind
    }

    func open(_ kind: TerminalKind, command: String, title: String, cwd: String) async -> Bool {
        state.withLock { $0.append(Launch(kind: kind, command: command, title: title, cwd: cwd)) }
        return succeeds
    }
}

/// Collects events emitted during an operation.
final class EventLog: Sendable {
    private let state = Mutex<[Furu3Event]>([])
    var events: [Furu3Event] { state.withLock { $0 } }
    var handler: Furu3EventHandler { { e in self.state.withLock { $0.append(e) } } }
}

/// Runs `body` and returns the Furu3Error it threw, or records a failure.
func furu3Error<T>(
    _ body: () async throws -> T, sourceLocation: SourceLocation = #_sourceLocation
) async -> Furu3Error? {
    do {
        _ = try await body()
        Issue.record("expected a Furu3Error, but the call succeeded", sourceLocation: sourceLocation)
    } catch let e as Furu3Error {
        return e
    } catch {
        Issue.record("expected a Furu3Error, got \(error)", sourceLocation: sourceLocation)
    }
    return nil
}
