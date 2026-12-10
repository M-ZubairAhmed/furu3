import Foundation

/// Finds a prior Claude session for a worktree.
///
/// Sessions live at `~/.claude/projects/<cwd with / replaced by ->/<session-id>.jsonl`.
/// One started with `claude --name <branch>` contains a
/// `{"type":"custom-title","customTitle":"<branch>"}` entry.
public struct ClaudeSessionLocator: Sendable {
    public var home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    public func projectDirectory(forWorktree path: String) -> URL {
        home.appendingPathComponent(".claude/projects")
            .appendingPathComponent(path.replacingOccurrences(of: "/", with: "-"))
    }

    /// Resumes the newest session titled `branch`, or starts a new one named after it.
    public func find(worktreePath: String, branch: String) -> ClaudeSession {
        let dir = projectDirectory(forWorktree: worktreePath)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else {
            return .new(name: branch)
        }

        let needle = Data(#""customTitle":"\#(jsonEscaped(branch))""#.utf8)
        let sessions = files
            .filter { $0.pathExtension == "jsonl" }
            .map { url in
                (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }

        for (url, _) in sessions {
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.range(of: needle) != nil {
                return .resume(id: url.deletingPathExtension().lastPathComponent)
            }
        }
        return .new(name: branch)
    }

    private func jsonEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
