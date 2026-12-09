import Foundation
import Supabase

/// Why AI drafting failed, from the `parse-reservation` function's `{code}`.
/// Each case has its own message so she knows whether to wait, shorten the
/// text, or that the AI credit has run out.
enum ReservationDraftError: LocalizedError, Equatable {
    case creditsExhausted, busy, tooLong, signedOut, notAvailable, refused, dailyLimit, oneAtATime, failed

    init(code: String?) {
        switch code {
        case "credits_exhausted": self = .creditsExhausted
        case "try_later":         self = .busy
        case "too_large":         self = .tooLong
        case "unauthorized":      self = .signedOut
        case "not_available":     self = .notAvailable
        case "refused":           self = .refused
        case "rate_limited":      self = .dailyLimit
        case "one_at_a_time":     self = .oneAtATime
        default:                  self = .failed
        }
    }

    var errorDescription: String? {
        switch self {
        case .creditsExhausted: return "AI drafting is out of credit right now. Scan without AI, or add the booking by hand."
        case .busy:             return "The AI service is busy. Try again in a minute."
        case .tooLong:          return "That text is too long to draft from. Paste just the booking part."
        case .signedOut:        return "AI drafting needs you to be signed in. Sign in again to draft with AI."
        // The account's family is not on fam_ai_allowed_families.
        case .notAvailable:     return "AI drafting is not available for this account. Use Scan, or add the booking by hand."
        case .refused:          return "The AI couldn't draft from that text. Try Scan, or add it by hand."
        case .dailyLimit:       return "That's today's AI drafting allowance used up. Try again tomorrow, or add the booking by hand."
        case .oneAtATime:       return "That text holds too much to draft at once. Paste one booking at a time."
        case .failed:           return "Couldn't draft bookings from that text. Try again, or use Scan."
        }
    }
}

/// Calls `parse-reservation` (horizon#17). Sends only the pasted text and the
/// trip's dates (so a date without a year can be placed); returns drafts and
/// writes nothing.
enum ReservationDrafter {
    private struct Payload: Encodable {
        var text: String
        var trip_start: String?
        var trip_end: String?
    }

    struct Response: Decodable { var items: [ReservationDraft] }

    static func draft(text: String, tripStart: Date?, tripEnd: Date?) async throws -> [ReservationDraft] {
        let payload = Payload(text: text, trip_start: tripStart.map(dateOnlyString(from:)),
                              trip_end: tripEnd.map(dateOnlyString(from:)))
        let options = FunctionInvokeOptions(headers: ["Content-Type": "application/json"],
                                            body: try JSONEncoder().encode(payload))
        do {
            let response: Response = try await supabase.functions.invoke("parse-reservation", options: options)
            return response.items
        } catch let FunctionsError.httpError(_, data) {
            throw ReservationDraftError(code: errorCode(in: data))
        } catch is DecodingError {
            throw ReservationDraftError.failed
        }
    }

    /// The `{code}` of an error body, nil when it isn't one.
    static func errorCode(in data: Data) -> String? {
        struct Body: Decodable { let code: String }
        return (try? JSONDecoder().decode(Body.self, from: data))?.code
    }
}
