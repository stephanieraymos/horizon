import SwiftUI
import MapKit
import CoreLocation

struct TripMapPin: Identifiable {
    let id = UUID()
    let name: String
    let coordinate: CLLocationCoordinate2D
    let systemImage: String
}

/// Geocodes a set of addresses and drops pins on a MapKit map. Renders nothing
/// until at least one address resolves, so trips without addresses show no map.
struct TripMapView: View {
    let entries: [(name: String, address: String, systemImage: String)]

    @State private var pins: [TripMapPin] = []
    @State private var position: MapCameraPosition = .automatic
    /// The addresses last geocoded. The entries arrive in stages (the destination
    /// fallback first, then the trip's bookings once its detail loads), so the
    /// work is keyed on them rather than done once.
    @State private var geocodedAddresses: [String]?

    var body: some View {
        Group {
            if !pins.isEmpty {
                Map(position: $position) {
                    ForEach(pins) { pin in
                        Marker(pin.name, systemImage: pin.systemImage, coordinate: pin.coordinate)
                            .tint(Theme.Colors.brand)
                    }
                }
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
            }
        }
        .task(id: entries.map(\.address)) {
            let addresses = entries.map(\.address)
            guard geocodedAddresses != addresses else { return }
            await geocodeAll()
            if !Task.isCancelled { geocodedAddresses = addresses }
        }
    }

    private func geocodeAll() async {
        let geocoder = CLGeocoder()
        var result: [TripMapPin] = []
        // Sequential — CLGeocoder throttles concurrent requests.
        for entry in entries where !entry.address.isEmpty {
            if let placemarks = try? await geocoder.geocodeAddressString(entry.address),
               let loc = placemarks.first?.location {
                result.append(TripMapPin(name: entry.name,
                                         coordinate: loc.coordinate,
                                         systemImage: entry.systemImage))
            }
        }
        // A newer set of entries replaced this run: leave the pins to it.
        guard !Task.isCancelled else { return }
        pins = result
        if let first = result.first {
            position = .region(MKCoordinateRegion(center: first.coordinate,
                                                  latitudinalMeters: 40000,
                                                  longitudinalMeters: 40000))
        }
    }
}
