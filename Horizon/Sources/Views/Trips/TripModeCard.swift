import SwiftUI
import AppShellKit

/// Trip Mode on a trip's detail (horizon#22): whether she is away on this trip today, and the
/// manual early start / early end. Shown only for a trip (not a party), and only to someone Trip
/// Mode can answer for: while anything it reads is loading or failed it shows nothing, never
/// "home". Setting a traveller (attendee row) is not done here yet: a non-traveller is told so.
struct TripModeCard: View {
    let trip: Trip

    @Environment(TripsStore.self) private var trips
    @Environment(FamilyStore.self) private var family
    @Environment(TripModeStore.self) private var tripMode
    @State private var isWorking = false
    /// Non-nil while "End Trip Mode?" is asking.
    @State private var confirmingEnd: Bool?

    private var today: String { TripModeDay.key(for: Date()) }

    /// What the card says and offers right now.
    enum Content: Equatable {
        case hidden
        case notTraveller
        case away(day: Int, of: Int)
        /// Another trip she is on (shorter, or overlapping) is the one Trip Mode follows today.
        case followingInnerTrip
        case canStart
        case endedEarly
        case off(hasOverride: Bool)
    }

    private var content: Content {
        guard trip.kind == .trip, trip.departDate != nil, !trip.archived,
              tripMode.hasLoaded, trips.hasLoaded, family.hasLoaded,
              let me = family.currentMember else { return .hidden }
        let candidate = tripMode.candidate(trip, me: me)
        guard candidate.isTraveller else {
            // Only worth saying while Trip Mode could be on for this trip: under way, or about to start.
            guard let start = candidate.startDay,
                  let toStart = TripModeDay.daysBetween(today, start), toStart <= TripModeRule.maxEarlyStartDays,
                  let toEnd = TripModeDay.daysBetween(today, candidate.endDay ?? start), toEnd >= 0
            else { return .hidden }
            return .notTraveller
        }
        let override = tripMode.override(for: trip.id)
        let state = tripMode.state(trips: trips, family: family, today: today)
        guard let window = TripModeRule.window(for: candidate, override: override?.days) else {
            // An override emptied the window (ended before it began): offer the way back.
            return override == nil ? .hidden : .endedEarly
        }
        if let away = state.away {
            if away.tripID == trip.id.uuidString { return .away(day: away.dayNumber, of: away.totalDays) }
            if window.dayNumber(on: today) != nil { return .followingInnerTrip }
        }
        if let toStart = TripModeDay.daysBetween(today, window.start), toStart > 0,
           toStart <= TripModeRule.maxEarlyStartDays, override?.startsOn == nil {
            return .canStart
        }
        if let toEnd = TripModeDay.daysBetween(window.end, today), toEnd > 0, window.endedEarly,
           let toPlannedEnd = TripModeDay.daysBetween(today, window.plannedEnd), toPlannedEnd >= 0 {
            return .endedEarly
        }
        return override == nil ? .hidden : .off(hasOverride: true)
    }

    var body: some View {
        switch content {
        case .hidden:
            EmptyView()
        case .notTraveller:
            card {
                Text("You're not listed as a traveller on this trip, so Trip Mode stays off for you.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        case .away(let day, let total):
            card {
                Text("Day \(day) of \(total)").font(.subheadline.weight(.semibold))
                    .contentTransition(.numericText())
                Button { confirmingEnd = true } label: {
                    Label("End Trip Mode", systemImage: "stop.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
                backToDates
            }
        case .followingInnerTrip:
            card {
                Text("Another trip you're on is under way, so Trip Mode is following that one today.")
                    .font(.subheadline).foregroundStyle(.secondary)
                backToDates
            }
        case .canStart:
            card {
                Text("Leaving soon? Start Trip Mode before your departure date.")
                    .font(.subheadline).foregroundStyle(.secondary)
                action("Start Trip Mode now", systemImage: "airplane.departure") { await tripMode.startNow(trip) }
            }
        case .endedEarly:
            card {
                Text("You ended Trip Mode early for this trip.")
                    .font(.subheadline).foregroundStyle(.secondary)
                backToDates
            }
        case .off:
            card { backToDates }
        }
    }

    @ViewBuilder private var backToDates: some View {
        if tripMode.override(for: trip.id) != nil {
            action("Back to trip dates", systemImage: "calendar.badge.clock") { await tripMode.backToTripDates(trip) }
        }
    }

    private func card<Body: View>(@ViewBuilder _ body: () -> Body) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Trip Mode", systemImage: "airplane.departure")
                .font(.headline).foregroundStyle(Theme.Colors.brand)
            body()
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .confirmDelete(item: $confirmingEnd,
                       title: { _ in "End Trip Mode?" },
                       message: { _ in "Trip Mode stops today for this trip." },
                       confirmLabel: "End Trip Mode",
                       action: { _ in
                           guard !isWorking else { return }
                           isWorking = true
                           Task { _ = await tripMode.endNow(trip); isWorking = false }
                       })
    }

    private func action(_ title: String, systemImage: String,
                        _ work: @escaping () async -> Bool) -> some View {
        Button {
            guard !isWorking else { return }
            isWorking = true
            Task { _ = await work(); isWorking = false }
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .disabled(isWorking)
    }
}
