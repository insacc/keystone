import Foundation
import SQLite3

/// Another browser's SQLite database, read from a private copy: the browser may
/// have it open and locked, and its recent writes may still sit in the -wal file.
final class SQLiteSnapshot {
    enum Failure: Error, Equatable {
        case cannotOpen(String)
        case query(String)
    }

    /// One result row; columns by index.
    struct Row {
        fileprivate let statement: OpaquePointer

        func text(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }

        func int64(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }

        func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    }

    private var db: OpaquePointer?
    private let folder: URL

    init(copying url: URL) throws {
        let manager = FileManager.default
        folder = manager.temporaryDirectory.appendingPathComponent("keystone-import-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try manager.copyItem(at: url, to: copy)
            for suffix in ["-wal", "-shm"] {
                let side = URL(fileURLWithPath: url.path + suffix)
                if manager.fileExists(atPath: side.path) {
                    try manager.copyItem(at: side, to: URL(fileURLWithPath: copy.path + suffix))
                }
            }
        } catch {
            try? manager.removeItem(at: folder)
            throw Failure.cannotOpen(url.lastPathComponent)
        }
        // Read-write on our copy, so SQLite can fold the -wal file in.
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            try? manager.removeItem(at: folder)
            throw Failure.cannotOpen(url.lastPathComponent)
        }
    }

    deinit {
        sqlite3_close(db)
        try? FileManager.default.removeItem(at: folder)
    }

    func forEachRow(_ sql: String, _ body: (Row) -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure.query(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return }
            guard step == SQLITE_ROW else { throw Failure.query(String(cString: sqlite3_errmsg(db))) }
            body(Row(statement: statement))
        }
    }
}
