import Foundation
import os

/// Diagnostics for endpoints that change without notice. Watch them with
/// `log stream --level info --predicate 'subsystem == "io.github.yixian-huang.quota-board"'`.
/// `--verbose` also prints every entry to stderr, details included.
enum Log {
    static let subsystem = "io.github.yixian-huang.quota-board"
    static let http = Channel("http")
    static let provider = Channel("provider")
    static let app = Channel("app")

    static let echo = CommandLine.arguments.contains("--verbose")

    struct Channel: Sendable {
        let category: String
        let logger: Logger

        init(_ category: String) {
            self.category = category
            logger = Logger(subsystem: Log.subsystem, category: category)
        }

        /// Something failed or was skipped. `detail` may hold response bodies or account
        /// data, so the unified log redacts it unless private data logging is on.
        func notice(_ message: String, detail: String? = nil) {
            if let detail {
                logger.notice("\(message, privacy: .public) \(detail, privacy: .private)")
            } else {
                logger.notice("\(message, privacy: .public)")
            }
            Log.write(category, message, detail)
        }

        /// Routine progress, kept in memory only.
        func info(_ message: String) {
            logger.info("\(message, privacy: .public)")
            Log.write(category, message, nil)
        }

        func debug(_ message: String) {
            logger.debug("\(message, privacy: .public)")
            Log.write(category, message, nil)
        }
    }

    private static func write(_ category: String, _ message: String, _ detail: String?) {
        guard echo else { return }
        var line = "[\(category)] \(message)"
        if let detail, !detail.isEmpty {
            line += " | \(detail)"
        }
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    /// The start of a response body on one line.
    static func snippet(_ data: Data, limit: Int = 300) -> String {
        let text = String(decoding: data.prefix(limit * 4), as: UTF8.self)
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? URLError {
            return "URLError \(error.code.rawValue): \(error.localizedDescription)"
        }
        return String(describing: error)
    }
}
