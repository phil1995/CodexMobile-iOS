import SwiftUI

// MARK: - Formatting Helpers

enum ContentViewFormatting {
    static func displayTitle(for thread: SessionThread) -> String {
        guard let preview = thread.preview?.trimmingCharacters(in: .whitespacesAndNewlines), !preview.isEmpty else {
            return "Untitled"
        }
        return preview
    }

    static func rateLimitFraction(_ window: RESTRateLimitWindow?) -> Double? {
        guard let window,
              let used = window.used,
              let limit = window.limit,
              limit > 0 else {
            return nil
        }

        let fraction = Double(used) / Double(limit)
        return min(max(fraction, 0), 1)
    }

    static func rateLimitTint(fraction: Double) -> Color {
        if fraction < 0.6 {
            return .green
        }
        if fraction < 0.85 {
            return .yellow
        }
        return .red
    }

    static func isLoadingStatus(_ value: String) -> Bool {
        value.localizedCaseInsensitiveContains("running")
            || value.localizedCaseInsensitiveContains("loading")
            || value.localizedCaseInsensitiveContains("fetching")
    }

    static func resetDescription(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("in ") {
            return "Resets \(raw)"
        }

        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let parsedDate = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
        guard let parsedDate else {
            return "Resets \(raw)"
        }

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "Resets \(formatter.localizedString(for: parsedDate, relativeTo: Date()))"
    }

    static func projectBaseName(from cwd: String) -> String {
        guard cwd != "Unknown CWD" else {
            return "Unknown Project"
        }

        let path = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            return "Unknown Project"
        }

        let base = URL(fileURLWithPath: path).lastPathComponent
        return base.isEmpty ? path : base
    }

    static func formatRateLimit(_ window: RESTRateLimitWindow?) -> String {
        guard let window else {
            return "n/a"
        }
        if let used = window.used, let limit = window.limit, limit == 100 {
            return "\(used)% used"
        }
        let used = window.used.map(String.init) ?? "?"
        let limit = window.limit.map(String.init) ?? "?"
        return "\(used)/\(limit)"
    }
}
