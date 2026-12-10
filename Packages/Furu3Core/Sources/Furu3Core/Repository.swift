import Foundation

/// A git repository (or one of its worktrees) that furu3 operates on.
public struct Repository: Sendable, Equatable {
    /// Top level of the working tree that was opened.
    public var root: URL
    /// Absolute, symlink-resolved path of the shared git dir (`--git-common-dir`).
    public var commonDir: URL

    public var name: String { root.lastPathComponent }

    public init(root: URL, commonDir: URL) {
        self.root = root
        self.commonDir = commonDir
    }

    /// Opens the repository containing `path`.
    public static func open(at path: URL, runner: CommandRunner = CommandRunner()) async throws -> Repository {
        guard let top = await runner.gitOptional(["rev-parse", "--show-toplevel"], in: path) else {
            throw Furu3Error.notARepository(path.path)
        }
        let root = URL(fileURLWithPath: top)
        guard let common = await resolveCommonDir(of: root, runner: runner) else {
            throw Furu3Error.notARepository(path.path)
        }
        return Repository(root: root, commonDir: common)
    }

    /// Absolute, symlink-resolved `--git-common-dir` of the repo at `dir`, or nil if it isn't one.
    static func resolveCommonDir(of dir: URL, runner: CommandRunner) async -> URL? {
        guard let raw = await runner.gitOptional(["rev-parse", "--git-common-dir"], in: dir) else { return nil }
        let url = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : dir.appendingPathComponent(raw)
        return PathUtil.resolved(url)
    }

    /// `foo/bar` → `foo-bar`, so a branch name is safe as a directory suffix.
    public static func directoryName(for branch: String) -> String {
        branch.replacingOccurrences(of: "/", with: "-")
    }

    /// `<parent of root>/<repo name>-<branch with / → ->`.
    public func conventionalWorktreePath(for branch: String) -> URL {
        PathUtil.resolved(
            root.deletingLastPathComponent().appendingPathComponent("\(name)-\(Self.directoryName(for: branch))")
        )
    }
}

public enum PathUtil {
    /// Standardized and symlink-resolved (`pwd -P` equivalent). Works for paths that don't exist.
    ///
    /// Uses realpath(3) rather than `URL.resolvingSymlinksInPath()`, which maps
    /// `/private/var/…` back to `/var/…` and so disagrees with paths git reports.
    public static func resolved(_ url: URL) -> URL {
        let path = url.path
        if let real = realpath(path, nil) {
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real))
        }
        // Doesn't exist (yet): resolve the deepest existing ancestor and re-append the rest.
        let parent = url.deletingLastPathComponent()
        if parent.path == path || path.isEmpty { return url }
        return resolved(parent).appendingPathComponent(url.lastPathComponent)
    }

    /// Expands `~/`, and makes relative paths relative to `base`.
    public static func expand(_ path: String, relativeTo base: URL, home: URL) -> URL {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        return base.appendingPathComponent(path)
    }

    /// How `list` displays a path, relative to `base` (the repo the command ran against):
    /// `.` for base itself, `sub/dir` inside it, `../sibling` next to it, else `~`-abbreviated.
    public static func shorten(_ path: String, base: String, home: String) -> String {
        let target = (path as NSString).standardizingPath
        let base = (base as NSString).standardizingPath
        if target == base { return "." }
        if target.hasPrefix(base + "/") { return String(target.dropFirst(base.count + 1)) }
        let targetParent = (target as NSString).deletingLastPathComponent
        let baseParent = (base as NSString).deletingLastPathComponent
        if targetParent == baseParent { return "../" + (target as NSString).lastPathComponent }
        if target == home { return "~" }
        if target.hasPrefix(home + "/") { return "~/" + target.dropFirst(home.count + 1) }
        return target
    }
}
