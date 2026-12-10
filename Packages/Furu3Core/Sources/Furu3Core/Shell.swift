import Foundation

/// Captured result of running an external command.
public struct CommandOutput: Sendable {
    public var stdout: String
    public var stderr: String
    public var status: Int32

    public var succeeded: Bool { status == 0 }

    /// stdout with the trailing newline(s) removed.
    public var trimmed: String {
        stdout.trimmingCharacters(in: .newlines)
    }
}

/// Runs external commands (git, osascript, cmux) and captures their output.
public struct CommandRunner: Sendable {
    /// Extra environment variables merged over the current process environment.
    public var environment: [String: String]

    public init(environment: [String: String] = [:]) {
        self.environment = environment
    }

    /// Runs `exe` (resolved through PATH via /usr/bin/env) with `args`.
    @discardableResult
    public func run(_ exe: String, _ args: [String], cwd: URL? = nil) async throws -> CommandOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [exe] + args
        if let cwd { process.currentDirectoryURL = cwd }
        var env = ProcessInfo.processInfo.environment
        // Never let git prompt for credentials or open an editor; we have no TTY to answer.
        env["GIT_TERMINAL_PROMPT"] = "0"
        for (k, v) in environment { env[k] = v }
        process.environment = env

        // Capture into temp files rather than pipes: a pipe only reaches EOF once every
        // holder of its write end exits, and git can leave detached children behind
        // (auto-maintenance), or concurrently spawned processes can inherit the fd.
        let tmp = FileManager.default.temporaryDirectory
        let outURL = tmp.appendingPathComponent("furu3-\(UUID().uuidString).out")
        let errURL = tmp.appendingPathComponent("furu3-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)
        process.standardOutput = outHandle
        process.standardError = errHandle
        process.standardInput = FileHandle.nullDevice

        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { p in cont.resume(returning: p.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                cont.resume(throwing: error)
            }
        }
        try? outHandle.close()
        try? errHandle.close()

        return CommandOutput(
            stdout: String(decoding: (try? Data(contentsOf: outURL)) ?? Data(), as: UTF8.self),
            stderr: String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self),
            status: status
        )
    }

    // MARK: git helpers

    /// Runs `git -C <dir> args…`, throwing `Furu3Error.git` on a nonzero exit.
    @discardableResult
    public func git(_ args: [String], in dir: URL) async throws -> CommandOutput {
        let out = try await run("git", ["-C", dir.path] + args)
        guard out.succeeded else {
            throw Furu3Error.git(args: args, stderr: out.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    /// Runs git and returns trimmed stdout, or nil if it failed or printed nothing.
    public func gitOptional(_ args: [String], in dir: URL) async -> String? {
        guard let out = try? await run("git", ["-C", dir.path] + args), out.succeeded else { return nil }
        let s = out.trimmed
        return s.isEmpty ? nil : s
    }

    /// Runs git and reports only whether it exited 0.
    public func gitSucceeds(_ args: [String], in dir: URL) async -> Bool {
        (try? await run("git", ["-C", dir.path] + args))?.succeeded ?? false
    }
}


/// POSIX-shell quoting, equivalent in effect to bash's `printf '%q'`.
public enum ShellQuote {
    private static let safe = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%_+=:,./-"
    )

    public static func quote(_ s: String) -> String {
        if s.isEmpty { return "''" }
        if s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
