import ArgumentParser
import Foundation
import Furu3Core

@main
struct Furu3: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "furu3",
        abstract: "Spin up a git worktree with a Claude session for any branch.",
        version: "0.1.0",
        subcommands: [Create.self, Remove.self, List.self, Prune.self]
    )

    /// Allows git-style `furu3 -C <repo> <subcommand> …` by moving leading `-C <repo>`
    /// options after the subcommand, where ArgumentParser expects them.
    static func main() async {
        var args = Array(CommandLine.arguments.dropFirst())
        var moved: [String] = []
        while args.count >= 2, args[0] == "-C" {
            moved += args.prefix(2)
            args.removeFirst(2)
        }
        if !moved.isEmpty, !args.isEmpty {
            args.insert(contentsOf: moved, at: 1)
        } else {
            args = moved + args
        }
        await main(args)
    }
}

struct GlobalOptions: ParsableArguments {
    @Option(name: .customShort("C"), help: ArgumentHelp("Run against the git repository at <repo>.", valueName: "repo"),
            completion: .directory)
    var repo: String?

    func manager() async throws -> WorktreeManager {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let url: URL
        if let repo {
            let expanded = (repo as NSString).expandingTildeInPath
            url = URL(fileURLWithPath: expanded, relativeTo: cwd).absoluteURL
        } else {
            url = cwd
        }
        return try await WorktreeManager.open(at: url)
    }
}

extension TerminalKind: @retroactive ExpressibleByArgument {}

/// Writes to stderr.
func printError(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

/// Runs `body`, turning a Furu3Error into "Error: …" on stderr and exit code 1.
func reportingErrors(_ body: () async throws -> Void) async throws {
    do {
        try await body()
    } catch let e as Furu3Error {
        if case .removalBlocked = e {
            printError(e.localizedDescription)
        } else {
            printError("Error: \(e.localizedDescription)")
        }
        throw ExitCode.failure
    }
}

/// Prints progress events the way mws.sh did.
let printEvent: Furu3EventHandler = { event in
    switch event {
    case .fetching:
        print("Fetching origin...")
    case .reusingWorktree(let branch, let path):
        print("Reusing existing worktree...")
        print("  Branch: \(branch) (existing worktree)")
        print("  Path:   \(path)")
    case .creatingWorktree(let branch, let source):
        print("Creating worktree...")
        print("  Branch: \(branch) (\(source))")
    case .launchingTerminal(let kind):
        print("Opening a \(kind.displayName) tab...")
    case .removing(let index, let total, let path):
        print(total > 1 ? "[\(index)/\(total)] Removing \(path)..." : "Removing worktree at \(path)...")
    case .removalFailed(let target, let message):
        printError("  removing \(target) failed: \(message)")
    case .deletingBranch(let b):
        print("  Deleting local branch \(b)...")
    case .branchAlreadyGone:
        print("    (branch not found or already deleted)")
    case .pruning:
        print("Pruning worktree metadata...")
    case .deletingOrphan(let b):
        print("  - \(b)")
    }
}
