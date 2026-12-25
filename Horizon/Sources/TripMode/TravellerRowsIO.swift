import Foundation
import Supabase

/// The server calls the traveller sync makes (horizon#36). `live` talks to Supabase; tests inject fakes.
/// Every write asks for the rows back (`.select("id")`): a refused write is a 2xx with no rows.
struct TravellerRowsIO {
    /// The trip's current `travelers` (a null column reads as empty); nil when the row can't be seen.
    var readTravellers: @MainActor @Sendable (_ tripID: UUID) async throws -> [String]?
    /// The trip's attendee rows, ordered, at most `limit`.
    var readRows: @MainActor @Sendable (_ tripID: UUID, _ limit: Int) async throws -> [TripAttendee]
    /// Sets the rows to `going`; returns how many came back.
    var setGoing: @MainActor @Sendable (_ ids: [UUID]) async throws -> Int
    /// Deletes the rows; returns how many came back.
    var delete: @MainActor @Sendable (_ ids: [UUID]) async throws -> Int
    /// Inserts one `going` row for a roster member (never a name-only row).
    var insert: @MainActor @Sendable (_ tripID: UUID, _ familyID: UUID, _ memberID: UUID) async throws -> Int

    static let pageLimit = 500

    /// Postgres unique_violation: someone else already added this person.
    static func isUniqueViolation(_ error: Error) -> Bool {
        (error as? PostgrestError)?.code == "23505"
    }

    static let live = TravellerRowsIO(
        readTravellers: { tripID in
            struct Row: Decodable { let travelers: [String]? }
            let rows: [Row] = try await supabase.from("fam_trips").select("travelers")
                .eq("id", value: tripID).limit(1).execute().value
            return rows.first.map { $0.travelers ?? [] }
        },
        readRows: { tripID, limit in
            try await supabase.from("fam_trip_attendees").select()
                .eq("trip_id", value: tripID).order("created_at").order("id").limit(limit).execute().value
        },
        setGoing: { ids in
            struct P: Encodable { let status = "going" }
            let rows: [WrittenRow] = try await supabase.from("fam_trip_attendees").update(P())
                .in("id", values: ids).select("id").execute().value
            return rows.count
        },
        delete: { ids in
            let rows: [WrittenRow] = try await supabase.from("fam_trip_attendees").delete()
                .in("id", values: ids).select("id").execute().value
            return rows.count
        },
        insert: { tripID, familyID, memberID in
            struct P: Encodable {
                let trip_id: UUID, family_id: UUID, member_id: UUID
                let status = "going"
            }
            let rows: [WrittenRow] = try await supabase.from("fam_trip_attendees")
                .insert(P(trip_id: tripID, family_id: familyID, member_id: memberID))
                .select("id").execute().value
            return rows.count
        }
    )
}
