import Foundation

public enum TerminalKind: String, Sendable, Codable, CaseIterable {
    case auto, cmux, ghostty, iterm, terminal, none

    /// Picks the terminal furu3 is running in from its environment.
    /// cmux embeds Ghostty and reports TERM_PROGRAM=ghostty, so it is checked first.
    public static func detect(environment env: [String: String], cmuxAvailable: Bool) -> TerminalKind {
        if let ws = env["CMUX_WORKSPACE_ID"], !ws.isEmpty, cmuxAvailable { return .cmux }
        switch env["TERM_PROGRAM"] {
        case "ghostty": return .ghostty
        case "iTerm.app": return .iterm
        case "Apple_Terminal": return .terminal
        default: return .none
        }
    }

    public var displayName: String {
        switch self {
        case .auto: return "auto"
        case .cmux: return "cmux"
        case .ghostty: return "Ghostty"
        case .iterm: return "iTerm2"
        case .terminal: return "Terminal.app"
        case .none: return "none"
        }
    }
}

/// Opens a new tab/workspace running a command. Swappable so tests never touch a real terminal.
public protocol TerminalLaunching: Sendable {
    /// Resolves `.auto` to a concrete terminal.
    func resolve(_ kind: TerminalKind) async -> TerminalKind
    /// Opens `kind` in `cwd`, running `command`, titled `title`. Returns false if it couldn't.
    func open(_ kind: TerminalKind, command: String, title: String, cwd: String) async -> Bool
}

/// Drives real terminals through osascript and the cmux CLI.
public struct SystemTerminalLauncher: TerminalLaunching {
    public var runner: CommandRunner
    public var environment: [String: String]

    public init(runner: CommandRunner = CommandRunner(), environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.runner = runner
        self.environment = environment
    }

    public func resolve(_ kind: TerminalKind) async -> TerminalKind {
        guard kind == .auto else { return kind }
        let hasCmux = (try? await runner.run("which", ["cmux"]))?.succeeded ?? false
        return TerminalKind.detect(environment: environment, cmuxAvailable: hasCmux)
    }

    public func open(_ kind: TerminalKind, command: String, title: String, cwd: String) async -> Bool {
        // Command and title go to AppleScript as argv so quotes in them can't break the script.
        let result: CommandOutput?
        switch kind {
        case .cmux:
            result = try? await runner.run("cmux", ["new-workspace", "--name", title, "--cwd", cwd, "--command", command])
        case .ghostty:
            let titleCmd = "printf '\\e]2;%s\\a' \(ShellQuote.quote(title))"
            result = try? await runner.run("osascript", ["-e", AppleScripts.ghostty, "--", command, titleCmd, "Ghostty"])
        case .iterm:
            result = try? await runner.run("osascript", ["-e", AppleScripts.iterm, "--", command, title])
        case .terminal:
            result = try? await runner.run("osascript", ["-e", AppleScripts.terminal, "--", command, title])
        case .auto, .none:
            return false
        }
        return result?.succeeded ?? false
    }
}

enum AppleScripts {
    /// Ghostty has no scripting API for tabs: send Cmd-T and type the command.
    /// Needs Accessibility permission for Ghostty.
    static let ghostty = """
        on run argv
            tell application (item 3 of argv) to activate
            tell application "System Events"
                keystroke "t" using command down
                delay 0.5
                keystroke (item 2 of argv & "; " & item 1 of argv)
                key code 36
            end tell
        end run
        """

    static let iterm = """
        on run argv
            tell application id "com.googlecode.iterm2"
                tell current window
                    set newTab to (create tab with default profile)
                    tell current session of newTab
                        set name to item 2 of argv
                        write text item 1 of argv
                    end tell
                end tell
            end tell
        end run
        """

    /// Terminal.app has no "new tab" verb; Cmd-T via System Events needs
    /// Accessibility permission for this terminal.
    static let terminal = """
        on run argv
            tell application "Terminal" to activate
            tell application "System Events" to keystroke "t" using command down
            delay 0.3
            tell application "Terminal"
                do script (item 1 of argv) in selected tab of front window
                set custom title of selected tab of front window to item 2 of argv
            end tell
        end run
        """
}
