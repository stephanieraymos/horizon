import Foundation

/// Read-only mirror of Bread's trip-link table: Bread's link between a bank charge and a
/// trip (and, when matched, a typed expense). Horizon NEVER writes this table; Bread owns it.
/// Decodable only, and tolerant: anything but `id` may be missing or odd, and an unknown
/// `mode` decodes to nil so TripSpend ignores the row instead of failing the whole page.
struct TripTxnLink: Decodable, Identifiable, Hashable {
    enum Mode: String { case include, exclude }

    let id: UUID
    var tripID: UUID?
    var personID: UUID?
    var bankTxnID: UUID?
    /// nil = a mode this build does not know; ignored by every total.
    var mode: Mode?
    /// Set when the link covers a typed expense (the FK nulls it when that expense is deleted).
    var expenseID: UUID?
    /// CENTS (the expense table is dollars). Converted in TripSpend only.
    var amountCents: Int?
    /// "yyyy-MM-dd" String on purpose: never turned into a Date.
    var txnDate: String?
    var merchant: String?
    var shared: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case tripID = "trip_id"
        case personID = "person_id"
        case bankTxnID = "bread_txn_id"
        case mode
        case expenseID = "expense_id"
        case amountCents = "amount_cents"
        case txnDate = "txn_date"
        case merchant, shared
    }

    /// The columns Horizon asks for.
    static let selectColumns = "id, trip_id, person_id, bread_txn_id, mode, expense_id, amount_cents, txn_date, merchant, shared"

    init(id: UUID = UUID(), tripID: UUID? = nil, personID: UUID? = nil, bankTxnID: UUID? = nil,
         mode: Mode? = .include, expenseID: UUID? = nil, cents amountCents: Int? = nil,
         txnDate: String? = nil, merchant: String? = nil, shared: Bool = false) {
        self.id = id; self.tripID = tripID; self.personID = personID; self.bankTxnID = bankTxnID
        self.mode = mode; self.expenseID = expenseID; self.amountCents = amountCents
        self.txnDate = txnDate; self.merchant = merchant; self.shared = shared
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        tripID = try? c.decodeIfPresent(UUID.self, forKey: .tripID)
        personID = try? c.decodeIfPresent(UUID.self, forKey: .personID)
        bankTxnID = try? c.decodeIfPresent(UUID.self, forKey: .bankTxnID)
        mode = (try? c.decodeIfPresent(String.self, forKey: .mode)).flatMap { Mode(rawValue: $0.lowercased()) }
        expenseID = try? c.decodeIfPresent(UUID.self, forKey: .expenseID)
        // bigint may arrive as an integer or (rarely) a whole-number double.
        if let n = try? c.decodeIfPresent(Int.self, forKey: .amountCents) {
            amountCents = n
        } else if let d = try? c.decodeIfPresent(Double.self, forKey: .amountCents), d.rounded() == d {
            amountCents = Int(d)
        } else {
            amountCents = nil
        }
        txnDate = (try? c.decodeIfPresent(String.self, forKey: .txnDate)).map { String($0.prefix(10)) }
        merchant = try? c.decodeIfPresent(String.self, forKey: .merchant)
        shared = (try? c.decodeIfPresent(Bool.self, forKey: .shared)) ?? false
    }
}

/// Read-only: a pair she told Bread is NOT the same purchase (expense, bank charge). Owner-only in RLS.
struct TripPairDismissal: Decodable, Hashable {
    let expenseID: UUID
    let txnID: UUID
    enum CodingKeys: String, CodingKey { case expenseID = "expense_id", txnID = "bread_txn_id" }
}
