import SwiftUI
import MapKit

struct AddDestinationView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var trip: TripManager
    @StateObject private var search = PlaceSearch()

    let existing: Destination?
    let onSave: (Destination, _ startNow: Bool) -> Void
    let onDelete: (() -> Void)?

    @State private var name: String
    @State private var subtitle: String
    @State private var coordinate: CLLocationCoordinate2D?
    @State private var radius: Double
    @State private var camera: MapCameraPosition
    @State private var isSearching = false
    @State private var confirmDelete = false
    @State private var resolving: MKLocalSearchCompletion?
    @State private var resolveFailed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private var mapHeight: CGFloat { typeSize.isAccessibilitySize ? 200 : 280 }

    init(
        existing: Destination? = nil,
        onSave: @escaping (Destination, _ startNow: Bool) -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        self.existing = existing
        self.onSave = onSave
        self.onDelete = onDelete
        _name = State(initialValue: existing?.name ?? "")
        _subtitle = State(initialValue: existing?.subtitle ?? "")
        _coordinate = State(initialValue: existing?.coordinate)
        _radius = State(initialValue: existing?.radius ?? 1000)
        if let existing {
            let span = max(existing.radius * 3, 2000)
            _camera = State(initialValue: .region(MKCoordinateRegion(
                center: existing.coordinate, latitudinalMeters: span, longitudinalMeters: span)))
        } else {
            _camera = State(initialValue: .userLocation(fallback: .automatic))
        }
    }

    private let presets: [Double] = [300, 500, 1000, 2000, 5000]

    var body: some View {
        NavigationStack {
            Group {
                // Swap to the results list as soon as search is focused, so the form
                // underneath never shifts around while the keyboard comes up.
                if isSearching {
                    resultsList
                } else {
                    editor
                }
            }
            .navigationTitle(existing == nil ? "New stop" : "Edit stop")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $search.query,
                isPresented: $isSearching,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search a station, stop or address"
            )
            .modifier(KeepToolbarWhileSearching())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(startNow: false) }
                        .disabled(!canSave)
                }
            }
            .onAppear { search.bias(to: trip.location) }
            .onChange(of: trip.location) { search.bias(to: trip.location) }
            .onChange(of: search.query) { resolveFailed = false }
            .confirmationDialog("Delete this stop?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete stop", role: .destructive) {
                    onDelete?()
                    dismiss()
                }
            } message: {
                Text("You can undo this for a few seconds from the home screen.")
            }
        }
    }

    // MARK: - Search results

    private var resultsList: some View {
        List {
            Section {
                if let here = trip.location {
                    Button {
                        useCurrentLocation(here)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Current location").foregroundStyle(.primary)
                                Text("Set your stop where you are now")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "location.fill").foregroundStyle(Color("AccentColor"))
                        }
                    }
                } else if !trip.isAuthorized {
                    Button {
                        if trip.authorization == .notDetermined {
                            trip.requestPermissions()
                        } else if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Turn on location to see places near you", systemImage: "location.slash")
                    }
                } else {
                    Label {
                        Text("Finding your location…").foregroundStyle(.secondary)
                    } icon: {
                        ProgressView()
                    }
                }
            }

            if resolveFailed {
                Section {
                    Label("Couldn't find that place. Try another result, or close search and tap the map.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.subheadline)
                }
            }

            Section {
                switch search.status {
                case .idle:
                    Text("Type a station, bus stop, landmark or address.")
                        .foregroundStyle(.secondary)
                case .searching where search.results.isEmpty:
                    Label {
                        Text("Searching…").foregroundStyle(.secondary)
                    } icon: {
                        ProgressView()
                    }
                case .failed:
                    Label("Can't search right now. Check your internet connection and try again.",
                          systemImage: "wifi.exclamationmark")
                        .foregroundStyle(.secondary)
                case .done where search.results.isEmpty:
                    Text("No places found for \"\(search.query)\".")
                        .foregroundStyle(.secondary)
                default:
                    ForEach(search.results, id: \.self) { result in
                        Button {
                            select(result)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.title).foregroundStyle(.primary)
                                    if !result.subtitle.isEmpty {
                                        Text(result.subtitle)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                if resolving == result { ProgressView() }
                            }
                        }
                        .disabled(resolving != nil)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        // Rows are buttons; keep their text neutral instead of the accent tint.
        .tint(.primary)
        .scrollDismissesKeyboard(.immediately)
    }

    // MARK: - Map + settings

    private var editor: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $name, prompt: Text("Home, Office, Central Station"))
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
            }

            Section {
                map
                    .frame(height: mapHeight)
                    .listRowInsets(EdgeInsets())
            } footer: {
                if coordinate == nil {
                    Label("Search above, or tap the map to drop a pin.", systemImage: "hand.tap")
                }
            }

            Section {
                LabeledContent("Wake me up within") {
                    Text(Format.distance(radius))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fontWeight(.semibold)
                }
                Slider(value: $radius, in: 200...10_000, step: 100) {
                    Text("Alarm distance")
                } minimumValueLabel: {
                    Text("200 m").font(.caption).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("10 km").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityValue(Format.distance(radius))
                Picker("Quick pick", selection: presetBinding) {
                    ForEach(presets, id: \.self) { preset in
                        Text(Format.distance(preset)).tag(Optional(preset))
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Alarm distance")
            } footer: {
                Text("On fast trains or highways, pick 2–5 km so you have time to get ready.")
            }

            Section {
                Button {
                    save(startNow: true)
                } label: {
                    Label("Save & start trip", systemImage: "alarm.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(!canSave)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if existing != nil, onDelete != nil {
                Section {
                    Button("Delete stop", role: .destructive) {
                        confirmDelete = true
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        // Only the keyboard slides up; the form underneath stays where it is.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let coordinate {
                    MapCircle(center: coordinate, radius: radius)
                        .foregroundStyle(Color.accentColor.opacity(0.18))
                        .stroke(Color.accentColor, lineWidth: 2)
                    Marker(name.isEmpty ? "Stop" : name, systemImage: "alarm.fill", coordinate: coordinate)
                        .tint(Color.accentColor)
                }
            }
            .onTapGesture { point in
                if let tapped = proxy.convert(point, from: .local) {
                    dropPin(at: tapped)
                }
            }
            .accessibilityLabel(coordinate == nil ? "Map. Search for a place to set your stop." : "Map showing your stop and alarm zone")
        }
    }

    /// The segmented quick-pick shows a selection only when the slider sits on a preset.
    private var presetBinding: Binding<Double?> {
        Binding(
            get: { presets.contains(radius) ? radius : nil },
            set: { if let value = $0 { withAnimation(reduceMotion ? nil : .snappy) { radius = value } } }
        )
    }

    // MARK: - Actions

    private var canSave: Bool { coordinate != nil }

    private func select(_ result: MKLocalSearchCompletion) {
        resolving = result
        resolveFailed = false
        Task {
            let found = await search.resolve(result)
            resolving = nil
            guard let found else {
                resolveFailed = true
                return
            }
            name = result.title
            subtitle = result.subtitle
            isSearching = false
            search.query = ""
            setCoordinate(found)
        }
    }

    private func useCurrentLocation(_ here: CLLocation) {
        isSearching = false
        search.query = ""
        dropPin(at: here.coordinate)
    }

    private func dropPin(at point: CLLocationCoordinate2D) {
        setCoordinate(point)
        CLGeocoder().reverseGeocodeLocation(
            CLLocation(latitude: point.latitude, longitude: point.longitude)
        ) { placemarks, _ in
            guard let placemark = placemarks?.first else { return }
            if name.isEmpty { name = placemark.name ?? placemark.locality ?? "Dropped pin" }
            subtitle = [placemark.locality, placemark.administrativeArea]
                .compactMap { $0 }
                .joined(separator: ", ")
        }
    }

    private func setCoordinate(_ new: CLLocationCoordinate2D) {
        coordinate = new
        withAnimation(reduceMotion ? nil : .snappy) {
            camera = .region(MKCoordinateRegion(
                center: new,
                latitudinalMeters: max(radius * 3, 2000),
                longitudinalMeters: max(radius * 3, 2000)
            ))
        }
    }

    private func save(startNow: Bool) {
        guard let coordinate else { return }
        let destination = Destination(
            id: existing?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "My stop" : name,
            subtitle: subtitle,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            radius: radius
        )
        onSave(destination, startNow)
        dismiss()
    }
}

/// Keeps Cancel / title / Save on screen while the search field is active
/// (iOS 17.1+). Without it the whole navigation bar slides away and the sheet jumps.
private struct KeepToolbarWhileSearching: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.1, *) {
            content.searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            content
        }
    }
}
