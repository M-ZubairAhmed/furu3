import Foundation

/// All worktree operations for one repository. Stateless; safe to share.
public struct WorktreeManager: Sendable {
    public var repo: Repository
    public var runner: CommandRunner
    public var launcher: any TerminalLaunching
    /// Home directory, used for `~` expansion and the Claude session lookup.
    public var home: URL

    /// Git config keys `create` records on new branches. Legacy mws.sh keys are still read.
    static let baseKeys = ["furu3Base", "mwsBase"]
    static let createdAtKeys = ["furu3CreatedAt", "mwsCreatedAt"]

    public init(
        repo: Repository,
        runner: CommandRunner = CommandRunner(),
        launcher: any TerminalLaunching = SystemTerminalLauncher(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.repo = repo
        self.runner = runner
        self.launcher = launcher
        self.home = home
    }

    /// Opens the repository at `path` and returns a manager for it.
    public static func open(
        at path: URL,
        runner: CommandRunner = CommandRunner(),
        launcher: any TerminalLaunching = SystemTerminalLauncher(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> WorktreeManager {
        let repo = try await Repository.open(at: path, runner: runner)
        return WorktreeManager(repo: repo, runner: runner, launcher: launcher, home: home)
    }

    // MARK: - Shared helpers

    func porcelain() async throws -> [PorcelainEntry] {
        let out = try await runner.git(["worktree", "list", "--porcelain"], in: repo.root)
        return WorktreePorcelain.parse(out.stdout)
    }

    func directoryExists(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    func refExists(_ ref: String) async -> Bool {
        await runner.gitSucceeds(["show-ref", "--verify", "--quiet", ref], in: repo.root)
    }

    func samePath(_ a: String, _ b: String) -> Bool {
        PathUtil.resolved(URL(fileURLWithPath: a)).path == PathUtil.resolved(URL(fileURLWithPath: b)).path
    }

    // MARK: - create

    /// Creates (or reuses) a worktree for `branch`, then opens a terminal running Claude in it.
    public func create(
        branch: String,
        base: String = "main",
        terminal: TerminalKind = .auto,
        onEvent: Furu3EventHandler = { _ in }
    ) async throws -> CreateResult {
        var worktreeURL = repo.conventionalWorktreePath(for: branch)
        var source: BranchSource?

        // Reuse the conventional directory only if it is a worktree of this repo on this branch.
        if directoryExists(worktreeURL) {
            let path = worktreeURL.path
            let top = await runner.gitOptional(["rev-parse", "--show-toplevel"], in: worktreeURL)
            guard let top, samePath(top, path),
                  let existingCommon = await Repository.resolveCommonDir(of: worktreeURL, runner: runner)
            else {
                throw Furu3Error.directoryNotAWorktree(path: path)
            }
            guard existingCommon.path == repo.commonDir.path else {
                throw Furu3Error.directoryInOtherRepository(path: path)
            }
            let existingBranch = await runner.gitOptional(["symbolic-ref", "--quiet", "--short", "HEAD"], in: worktreeURL)
            guard existingBranch == branch else {
                throw Furu3Error.directoryOnOtherBranch(path: path, branch: existingBranch)
            }
            source = .existingWorktree
            onEvent(.reusingWorktree(branch: branch, path: path))
        }

        // A branch can be checked out in only one worktree. If another one already
        // holds it, reuse that — unless it's the main repo or the one we're operating on.
        if source == nil {
            let entries = try await porcelain()
            if let holderIndex = entries.firstIndex(where: { $0.branch == branch }) {
                let holder = entries[holderIndex].path
                if holderIndex == 0 || samePath(holder, repo.root.path) {
                    throw Furu3Error.branchCheckedOutInMainRepo(branch: branch, repoPath: holder, base: base)
                }
                worktreeURL = URL(fileURLWithPath: holder)
                source = .existingWorktree
                onEvent(.reusingWorktree(branch: branch, path: holder))
            }
        }

        if source == nil {
            // Fetch first so origin/<branch> and origin/<base> are current. A stale ref
            // could miss a recently pushed branch and create a duplicate instead of tracking it.
            onEvent(.fetching)
            let fetch = try await runner.run("git", ["-C", repo.root.path, "fetch", "origin"])
            guard fetch.succeeded else {
                throw Furu3Error.fetchFailed(fetch.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }

            let path = worktreeURL.path
            if await refExists("refs/heads/\(branch)") {
                source = .localBranch
                onEvent(.creatingWorktree(branch: branch, source: .localBranch))
                try await runner.git(["worktree", "add", path, branch], in: repo.root)
            } else if await refExists("refs/remotes/origin/\(branch)") {
                let s = BranchSource.trackingRemote("origin/\(branch)")
                source = s
                onEvent(.creatingWorktree(branch: branch, source: s))
                try await runner.git(["worktree", "add", "-b", branch, path, "origin/\(branch)"], in: repo.root)
            } else {
                // New branch from the just-fetched origin/<base>, or local <base> if origin lacks it.
                let start = await refExists("refs/remotes/origin/\(base)") ? "origin/\(base)" : base
                let s = BranchSource.new(startPoint: start)
                source = s
                onEvent(.creatingWorktree(branch: branch, source: s))
                try await runner.git(["worktree", "add", "-b", branch, "--no-track", path, start], in: repo.root)
                // Upstream is origin/<same name>, not origin/<base>. The remote ref doesn't
                // exist yet; the first push creates it.
                let wt = URL(fileURLWithPath: path)
                try await runner.git(["config", "branch.\(branch).remote", "origin"], in: wt)
                try await runner.git(["config", "branch.\(branch).merge", "refs/heads/\(branch)"], in: wt)
                try await runner.git(["config", "branch.\(branch).\(Self.baseKeys[0])", base], in: wt)
                try await runner.git(
                    ["config", "branch.\(branch).\(Self.createdAtKeys[0])", String(Int(Date().timeIntervalSince1970))],
                    in: wt
                )
            }
        }

        let worktreePath = PathUtil.resolved(worktreeURL).path
        let session = ClaudeSessionLocator(home: home).find(worktreePath: worktreePath, branch: branch)
        let command = session.shellCommand(worktreePath: worktreePath)

        let kind = await launcher.resolve(terminal)
        var opened = false
        if kind != .none && kind != .auto {
            onEvent(.launchingTerminal(kind))
            opened = await launcher.open(kind, command: command, title: branch, cwd: worktreePath)
        }

        return CreateResult(
            worktreePath: worktreePath,
            branch: branch,
            source: source ?? .existingWorktree,
            claudeSession: session,
            launch: LaunchOutcome(terminal: kind, opened: opened, command: command)
        )
    }

    // MARK: - list

    /// All worktrees, oldest branch first; ones with an unknown creation time last.
    public func list() async throws -> [Worktree] {
        let entries = try await porcelain()
        var result: [Worktree] = []
        for (index, entry) in entries.enumerated() {
            var wt = Worktree(
                path: entry.path, head: entry.head, branch: entry.branch,
                isMain: index == 0, isPrunable: entry.isPrunable
            )
            if let branch = entry.branch {
                let dirName = (entry.path as NSString).lastPathComponent
                if dirName != repo.name {
                    let prefix = "\(repo.name)-"
                    let suffix = dirName.hasPrefix(prefix) ? String(dirName.dropFirst(prefix.count)) : dirName
                    wt.nameMismatch = suffix != Repository.directoryName(for: branch)
                }
                let dir = URL(fileURLWithPath: entry.path)
                if directoryExists(dir) {
                    wt.upstream = await runner.gitOptional(
                        ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: dir
                    )
                    wt.base = await recordedBase(branch: branch, in: dir)
                    wt.createdAt = await recordedCreatedAt(branch: branch, in: dir)
                }
            }
            result.append(wt)
        }
        return result.enumerated().sorted { a, b in
            switch (a.element.createdAt, b.element.createdAt) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Base recorded by `create`, else the oldest reflog "Created from <ref>" entry.
    func recordedBase(branch: String, in dir: URL) async -> String? {
        for key in Self.baseKeys {
            if let v = await runner.gitOptional(["config", "--get", "branch.\(branch).\(key)"], in: dir) { return v }
        }
        guard let reflog = await runner.gitOptional(["reflog", "show", "--no-abbrev", "refs/heads/\(branch)"], in: dir)
        else { return nil }
        let marker = "Created from "
        guard let line = reflog.split(separator: "\n").last(where: { $0.contains(marker) }),
              let range = line.range(of: marker)
        else { return nil }
        var ref = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        for prefix in ["refs/remotes/", "refs/heads/"] where ref.hasPrefix(prefix) {
            ref = String(ref.dropFirst(prefix.count))
        }
        return ref.isEmpty ? nil : ref
    }

    /// Timestamp recorded by `create`, else the oldest reflog entry's time.
    func recordedCreatedAt(branch: String, in dir: URL) async -> Date? {
        for key in Self.createdAtKeys {
            if let v = await runner.gitOptional(["config", "--get", "branch.\(branch).\(key)"], in: dir),
               let ts = TimeInterval(v) {
                return Date(timeIntervalSince1970: ts)
            }
        }
        guard let reflog = await runner.gitOptional(["reflog", "show", "--date=unix", "refs/heads/\(branch)"], in: dir),
              let last = reflog.split(separator: "\n").last,
              let open = last.range(of: "@{"),
              let close = last[open.upperBound...].firstIndex(of: "}"),
              let ts = TimeInterval(last[open.upperBound..<close])
        else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    // MARK: - remove

    /// Resolves targets to worktrees. Throws if any is missing, isn't a worktree of
    /// this repo, or is the main worktree. Duplicates (same path) are dropped.
    public func resolve(_ targets: [RemovalTarget]) async throws -> [ResolvedTarget] {
        let entries = try await porcelain()
        guard let main = entries.first else { throw Furu3Error.notARepository(repo.root.path) }
        var resolved: [ResolvedTarget] = []

        for target in targets {
            let entry: PorcelainEntry
            switch target {
            case .branch(let branch):
                if let e = entries.first(where: { $0.branch == branch }) {
                    entry = e
                } else {
                    let conventional = repo.conventionalWorktreePath(for: branch)
                    guard let e = entries.first(where: { samePath($0.path, conventional.path) }) else {
                        throw Furu3Error.worktreeNotFound("no worktree has branch '\(branch)' checked out")
                    }
                    entry = e
                }
            case .path(let raw):
                let url = PathUtil.expand(raw, relativeTo: repo.root, home: home)
                guard directoryExists(url) else { throw Furu3Error.worktreeNotFound(url.path) }
                guard let e = entries.first(where: { samePath($0.path, url.path) }) else {
                    throw Furu3Error.notAWorktreeOfRepository(PathUtil.resolved(url).path)
                }
                entry = e
            }

            if samePath(entry.path, main.path) {
                throw Furu3Error.refusingToRemoveMainWorktree(entry.path)
            }
            guard directoryExists(URL(fileURLWithPath: entry.path)) else {
                throw Furu3Error.worktreeNotFound("\(entry.path) (directory is gone; run 'furu3 prune')")
            }
            if resolved.contains(where: { samePath($0.path, entry.path) }) { continue }
            resolved.append(ResolvedTarget(target: target, path: entry.path, branch: entry.branch))
        }
        return resolved
    }

    /// Why each target would lose work if removed. Empty means all are safe.
    public func check(_ targets: [ResolvedTarget]) async throws -> [RemovalBlock] {
        var blocks: [RemovalBlock] = []
        for t in targets {
            let problems = try await problems(for: t)
            if !problems.isEmpty { blocks.append(RemovalBlock(target: t.target, problems: problems)) }
        }
        return blocks
    }

    func problems(for t: ResolvedTarget) async throws -> [RemovalProblem] {
        let dir = URL(fileURLWithPath: t.path)
        var problems: [RemovalProblem] = []

        let status = try await runner.git(["status", "--porcelain"], in: dir)
        if !status.trimmed.isEmpty { problems.append(.uncommittedChanges) }

        if let branch = t.branch {
            if let upstream = await runner.gitOptional(
                ["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: dir
            ) {
                let ahead = Int(try await runner.git(["rev-list", "--count", "\(upstream)..HEAD"], in: dir).trimmed) ?? 0
                if ahead > 0 { problems.append(.ahead(count: ahead, upstream: upstream)) }
            } else {
                // No upstream that resolves (never pushed, or the remote branch is gone).
                // `branch -D` would lose commits no other branch or remote ref contains.
                let lost = Int(try await runner.git(
                    ["rev-list", "--count", "HEAD", "--not", "--exclude=\(branch)", "--branches", "--remotes"],
                    in: dir
                ).trimmed) ?? 0
                if lost > 0, !(await isSquashMerged(branch: branch, in: dir)) {
                    problems.append(.unpushedCommits(count: lost))
                }
            }
        } else if let head = await runner.gitOptional(["rev-parse", "HEAD"], in: dir) {
            // Detached: commits reachable only from this HEAD would become unreachable.
            let containing = await runner.gitOptional(
                ["for-each-ref", "--contains", head, "--count=1", "refs/heads", "refs/remotes"], in: dir
            )
            if containing == nil { problems.append(.unreachableDetachedHead(sha: head)) }
        }
        return problems
    }

    /// True when the branch's whole change set already exists on its base as a single
    /// patch-equivalent commit, i.e. it was squash-merged (common for GitHub PRs, whose
    /// branch is then deleted, leaving the original commits on no other ref).
    ///
    /// Builds a throwaway commit with the branch's tree on top of its merge-base and asks
    /// `git cherry` whether the base already has an equivalent patch. Purely local. If the
    /// base later touched the same lines the patch ids differ and this returns false, so
    /// the branch stays protected.
    func isSquashMerged(branch: String, in dir: URL) async -> Bool {
        let recorded = await recordedConfigBase(branch: branch, in: dir)
        var candidates: [String] = []
        if let recorded { candidates += ["origin/\(recorded)", recorded] }
        if let originHead = await runner.gitOptional(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], in: dir) {
            candidates.append(originHead)
        }
        candidates += ["origin/main", "main"]

        var seen = Set<String>()
        for base in candidates where seen.insert(base).inserted {
            guard await runner.gitSucceeds(["rev-parse", "--verify", "--quiet", "\(base)^{commit}"], in: dir),
                  let mergeBase = await runner.gitOptional(["merge-base", base, "HEAD"], in: dir),
                  let tree = await runner.gitOptional(["rev-parse", "HEAD^{tree}"], in: dir),
                  let tmp = await runner.gitOptional(
                      ["commit-tree", tree, "-p", mergeBase, "-m", "furu3 squash check"], in: dir
                  ),
                  let cherry = await runner.gitOptional(["cherry", base, tmp], in: dir)
            else { continue }
            if cherry.hasPrefix("-") { return true }
        }
        return false
    }

    func recordedConfigBase(branch: String, in dir: URL) async -> String? {
        for key in Self.baseKeys {
            if let v = await runner.gitOptional(["config", "--get", "branch.\(branch).\(key)"], in: dir) { return v }
        }
        return nil
    }

    /// Removes worktrees and deletes their branches.
    ///
    /// Without `force`, every target is checked first and nothing is removed unless all
    /// are safe (`Furu3Error.removalBlocked`). With `force`, checks are skipped, dirty
    /// worktrees are discarded, and a failure on one target doesn't stop the rest.
    public func remove(
        _ targets: [RemovalTarget],
        force: Bool = false,
        onEvent: Furu3EventHandler = { _ in }
    ) async throws -> RemoveReport {
        guard !targets.isEmpty else { throw Furu3Error.noTargets }
        let resolved = try await resolve(targets)

        if !force {
            let blocks = try await check(resolved)
            if !blocks.isEmpty { throw Furu3Error.removalBlocked(blocks) }
        }

        // Run from the main worktree so removing the one we were opened in still works.
        let mainDir = URL(fileURLWithPath: try await porcelain().first?.path ?? repo.root.path)
        var report = RemoveReport(removed: [], failed: [])

        for (i, t) in resolved.enumerated() {
            onEvent(.removing(index: i + 1, total: resolved.count, path: t.path))
            var args = ["worktree", "remove"]
            if force { args.append("--force") }
            args.append(t.path)
            let out = try await runner.run("git", ["-C", mainDir.path] + args)
            guard out.succeeded else {
                let msg = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                report.failed.append(.init(target: t.target, message: msg))
                onEvent(.removalFailed(target: t.target, message: msg))
                continue
            }
            if let branch = t.branch {
                onEvent(.deletingBranch(branch))
                if !(await runner.gitSucceeds(["branch", "-D", branch], in: mainDir)) {
                    onEvent(.branchAlreadyGone(branch))
                }
            }
            report.removed.append(t.target)
        }
        return report
    }

    // MARK: - prune

    /// Prunes stale worktree metadata and deletes branches whose worktree directory is gone.
    public func prune(dryRun: Bool = false, onEvent: Furu3EventHandler = { _ in }) async throws -> PruneReport {
        let orphans = try await porcelain().filter(\.isPrunable).compactMap(\.branch)
        onEvent(.pruning)
        let args = dryRun ? ["worktree", "prune", "-n", "-v"] : ["worktree", "prune", "-v"]
        let out = try await runner.git(args, in: repo.root)
        // `prune -v` reports on stderr.
        let pruneOutput = (out.stdout + out.stderr).trimmingCharacters(in: .whitespacesAndNewlines)

        var deleted: [String] = []
        if !dryRun {
            for branch in orphans {
                onEvent(.deletingOrphan(branch))
                if await runner.gitSucceeds(["branch", "-D", branch], in: repo.root) {
                    deleted.append(branch)
                } else {
                    onEvent(.branchAlreadyGone(branch))
                }
            }
        }
        return PruneReport(orphanedBranches: orphans, deletedBranches: deleted, dryRun: dryRun, pruneOutput: pruneOutput)
    }
}
