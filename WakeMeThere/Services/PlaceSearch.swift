import Foundation
import MapKit

/// Autocomplete for stops, stations and addresses, biased towards where you are.
@MainActor
final class PlaceSearch: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle        // nothing typed yet
        case searching   // waiting for suggestions
        case done        // suggestions (possibly none) are in
        case failed      // the lookup failed, usually no network
    }

    @Published var query = "" {
        didSet { queryChanged() }
    }
    @Published private(set) var results: [MKLocalSearchCompletion] = []
    @Published private(set) var status: Status = .idle

    private let completer = MKLocalSearchCompleter()
    private var region: MKCoordinateRegion?

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    /// Keep suggestions near the user. Called whenever a new location arrives,
    /// not just when the sheet opens, so a late GPS fix still helps.
    func bias(to location: CLLocation?) {
        guard let location else { return }
        let biased = MKCoordinateRegion(
            center: location.coordinate,
            latitudinalMeters: 100_000,
            longitudinalMeters: 100_000
        )
        region = biased
        completer.region = biased
    }

    private func queryChanged() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            completer.cancel()
            results = []
            status = .idle
        } else {
            status = .searching
            completer.queryFragment = trimmed
        }
    }

    /// Turns a suggestion into coordinates. If MapKit can't resolve the suggestion
    /// itself, it falls back to a plain text search for the same place.
    func resolve(_ completion: MKLocalSearchCompletion) async -> CLLocationCoordinate2D? {
        if let item = try? await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start().mapItems.first {
            return coordinate(of: item)
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = [completion.title, completion.subtitle]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        if let region { request.region = region }
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        return coordinate(of: item)
    }

    private func coordinate(of item: MKMapItem) -> CLLocationCoordinate2D {
        if #available(iOS 26.0, *) {
            return item.location.coordinate
        } else {
            return item.placemark.coordinate
        }
    }
}

extension PlaceSearch: MKLocalSearchCompleterDelegate {
    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let results = completer.results
        Task { @MainActor in
            self.results = results
            self.status = self.query.trimmingCharacters(in: .whitespaces).isEmpty ? .idle : .done
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        // MapKit reports "nothing matched" as an error too; that is an empty result, not a failure.
        let nothingMatched = (error as? MKError)?.code == .placemarkNotFound
        Task { @MainActor in
            guard !self.query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            if nothingMatched { self.results = [] }
            self.status = nothingMatched || !self.results.isEmpty ? .done : .failed
        }
    }
}
