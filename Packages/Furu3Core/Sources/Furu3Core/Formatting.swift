import Foundation

/// Box-drawing table, as printed by `furu3 list`.
public enum TableRenderer {
    public static func render(headers: [String], rows: [[String]]) -> String {
        let ncols = headers.count
        var widths = headers.map(\.count)
        for row in rows {
            for i in 0..<ncols {
                widths[i] = max(widths[i], (i < row.count ? row[i] : "").count)
            }
        }

        func border(_ left: String, _ mid: String, _ right: String) -> String {
            left + widths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: mid) + right
        }
        func line(_ cells: [String]) -> String {
            "│" + (0..<ncols).map { i in
                let cell = i < cells.count ? cells[i] : ""
                return " " + cell + String(repeating: " ", count: widths[i] - cell.count) + " "
            }.joined(separator: "│") + "│"
        }

        var out = [border("┌", "┬", "┐"), line(headers), border("├", "┼", "┤")]
        out += rows.map(line)
        out.append(border("└", "┴", "┘"))
        return out.joined(separator: "\n")
    }
}

public enum WorktreeTable {
    public static let headers = ["BranchName", "BaseBranch", "GitOrigin", "CreatedAt", "LocalPath"]

    /// `dd-MM-yy HH:mm` in the local time zone.
    public static func formatDate(_ date: Date?, timeZone: TimeZone = .current) -> String {
        guard let date else { return "-" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "dd-MM-yy HH:mm"
        return f.string(from: date)
    }

    public static func rows(
        _ worktrees: [Worktree], base: String, home: String, timeZone: TimeZone = .current
    ) -> [[String]] {
        worktrees.map { wt in
            [
                (wt.nameMismatch ? "! " : "") + (wt.branch ?? "(detached)"),
                wt.base ?? "-",
                wt.upstream ?? "-",
                formatDate(wt.createdAt, timeZone: timeZone),
                PathUtil.shorten(wt.path, base: base, home: home),
            ]
        }
    }
}
