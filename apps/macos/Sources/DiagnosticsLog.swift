import Foundation

// DiagnosticsLog.swift - a small local log of failures, so a "can't connect" report
// can be traced afterwards. It records event names, codes and timings only: never
// an API key, a token, or anything the user dictated.
//
// ~/Library/Logs/TypeLeast/typeleast.log, rotated to typeleast.log.1 at 256 KB.

enum DiagnosticsLog {
    /// TYPELEAST_LOG_DIR keeps test runs out of the user's own log.
    static let directory: URL = {
        if let override = ProcessInfo.processInfo.environment["TYPELEAST_LOG_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/TypeLeast", isDirectory: true)
    }()
    static let file = directory.appendingPathComponent("typeleast.log")
    static let maxBytes = 256 * 1024

    private static let queue = DispatchQueue(label: "TypeLeast.diagnostics")
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Append one line: `<time> <event> key=value …`. Values are trimmed to one line.
    static func safeField(_ key: String, _ value: String) -> String {
        // Exception text and provider metadata can include private URLs, paths or content.
        guard ["status", "code", "ms", "attempt", "bytes"].contains(key) else { return "[omitted]" }
        return String(value.filter { $0.isASCII && ($0.isNumber || $0.isLetter || "-_.".contains($0)) }.prefix(64))
    }

    static func write(_ event: String, _ fields: KeyValuePairs<String, String> = [:]) {
        let time = formatter.string(from: Date())
        var line = time + " " + event
        for (key, value) in fields {
            let flat = safeField(key, value)
            line += " " + key + "=" + String(flat)
        }
        line += "\n"
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            if let size = (try? fm.attributesOfItem(atPath: file.path)[.size]) as? Int, size > maxBytes {
                let old = directory.appendingPathComponent("typeleast.log.1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: file, to: old)
            }
            // The throwing calls: on a full disk the old ones raise an exception that ends the app.
            if let handle = try? FileHandle(forWritingTo: file) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
                try? handle.close()
            } else {
                try? Data(line.utf8).write(to: file)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}
