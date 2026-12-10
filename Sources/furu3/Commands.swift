import ArgumentParser
import Foundation
import Furu3Core

struct Create: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Create or reuse a worktree for a branch and open Claude in a new terminal tab.",
        discussion: """
            Fetches origin first and fails if the fetch fails. If <branch> exists locally or on \
            origin it is reused; otherwise it is created from origin/<base> (or local <base> if \
            origin has no such branch). The worktree lives at <repo-parent>/<repo>-<branch>, with \
            '/' replaced by '-'. A prior Claude session named after the branch is resumed.
            """
    )

    @OptionGroup var global: GlobalOptions

    @Argument(help: "Branch to work on.")
    var branch: String

    @Option(help: "Base branch for a new branch.")
    var base: String = "main"

    @Option(help: "Terminal to open: \(TerminalKind.allCases.map(\.rawValue).joined(separator: ", ")).")
    var terminal: TerminalKind = .auto

    func run() async throws {
        try await reportingErrors {
            let r = try await global.manager().create(branch: branch, base: base, terminal: terminal, onEvent: printEvent)
            print("")
            print("Workspace ready!")
            print("  Worktree : \(r.worktreePath)")
            print("  Branch   : \(r.branch) (\(r.source))")
            switch r.claudeSession {
            case .resume(let id): print("  Claude   : resuming session \(id)")
            case .new: print("  Claude   : new session")
            }
            if !r.launch.opened {
                print("")
                if r.launch.terminal == .none, terminal == .none {
                    print("Start Claude with:")
                } else {
                    print("Couldn't open a tab in this terminal (\(r.launch.terminal.displayName)); start Claude with:")
                }
                print("  \(r.launch.command)")
            }
        }
    }
}

struct Remove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Remove worktrees and delete their branches.",
        discussion: """
            Without --force, every target is checked first and nothing is removed unless all are \
            safe: no uncommitted changes, not ahead of upstream, no commits that exist on no other \
            branch or remote (squash-merged branches are recognised as safe), and for detached \
            worktrees a HEAD that some branch contains. --force skips the checks and discards work.
            """,
        aliases: ["rm"]
    )

    @OptionGroup var global: GlobalOptions

    @Argument(help: "Branches whose worktrees to remove.")
    var branches: [String] = []

    @Option(name: .long, help: ArgumentHelp(
        "Worktree path to remove (absolute, ~/…, or relative to the repo). Repeatable. Works for detached worktrees.",
        valueName: "path"
    ))
    var path: [String] = []

    @Flag(name: .shortAndLong, help: "Skip safety checks and discard uncommitted/unpushed work.")
    var force = false

    func validate() throws {
        if branches.isEmpty && path.isEmpty {
            throw ValidationError("pass at least one branch or --path")
        }
    }

    func run() async throws {
        try await reportingErrors {
            let targets = branches.map(RemovalTarget.branch) + path.map(RemovalTarget.path)
            let report = try await global.manager().remove(targets, force: force, onEvent: printEvent)
            print("")
            if report.failed.isEmpty {
                print("Done. Removed \(report.removed.count)/\(report.total).")
            } else {
                print("Done. Removed \(report.removed.count)/\(report.total) (failed: \(report.failed.count)).")
                throw ExitCode.failure
            }
        }
    }
}

struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the repository's worktrees.",
        discussion: "A '!' before a branch means the directory name doesn't match the checked-out branch.",
        aliases: ["ls"]
    )

    @OptionGroup var global: GlobalOptions

    @Flag(help: "Print JSON instead of a table.")
    var json = false

    func run() async throws {
        try await reportingErrors {
            let manager = try await global.manager()
            let worktrees = try await manager.list()
            if json {
                let enc = JSONEncoder()
                enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                enc.dateEncodingStrategy = .iso8601
                print(String(decoding: try enc.encode(worktrees), as: UTF8.self))
            } else {
                let rows = WorktreeTable.rows(
                    worktrees, base: manager.repo.root.path, home: manager.home.path
                )
                print(TableRenderer.render(headers: WorktreeTable.headers, rows: rows))
            }
        }
    }
}

struct Prune: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Remove stale worktree metadata and delete branches whose worktree directory is gone."
    )

    @OptionGroup var global: GlobalOptions

    @Flag(help: "Show what would be pruned without changing anything.")
    var dryRun = false

    func run() async throws {
        try await reportingErrors {
            let r = try await global.manager().prune(dryRun: dryRun, onEvent: { event in
                if case .pruning = event { printEvent(event) }
            })
            if !r.pruneOutput.isEmpty { print(r.pruneOutput) }
            if r.orphanedBranches.isEmpty {
                print("No orphaned branches to delete.")
                return
            }
            print("")
            print(dryRun ? "Would delete orphaned branches:" : "Deleted orphaned branches:")
            for b in r.orphanedBranches {
                let note = (!dryRun && !r.deletedBranches.contains(b)) ? " (not found or already deleted)" : ""
                print("  - \(b)\(note)")
            }
        }
    }
}
