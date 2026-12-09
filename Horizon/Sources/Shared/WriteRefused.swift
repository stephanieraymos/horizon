import Foundation

/// RLS answers a refused UPDATE/DELETE with 2xx and NO rows, not an error, so a
/// write that only `.execute()`s reads a refusal as success: the row vanishes from
/// the screen and comes back on the next load (horizon#2). Every targeted
/// update/delete asks for its row back with `.select("id")` and passes the answer
/// through `WrittenRows.require`.
struct WriteRefused: LocalizedError {
    var errorDescription: String? {
        "You don't have permission to change this. Ask a family admin."
    }
}

/// The `.select("id")` answer of a write.
struct WrittenRow: Decodable { let id: UUID }

enum WrittenRows {
    /// Throws when a write aimed at a row that exists came back with none.
    /// `refusal` lets a caller keep a more specific message (`ExpenseWriteRefused`).
    static func require<Row>(_ rows: [Row], refusal: @autoclosure () -> Error = WriteRefused()) throws {
        if rows.isEmpty { throw refusal() }
    }
}
