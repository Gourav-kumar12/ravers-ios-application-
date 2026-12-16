//
//  PartyMapView.swift
//  Raverse-ios
//
//  Every party on a map, one pin per venue. Tapping a pin shows the party card (several cards when
//  more than one party is at the same place); the card opens the party, and Directions opens Maps.
//
import MapKit
import SwiftUI
import UIKit

struct PartyMapView: View {
    let events: [Event]
    /// The city picked on the Party screen; the map starts there. Nil frames every pin.
    let focusCity: String?
    let savedIDs: Set<String>
    let onSave: (Event) -> Void
    let onOpen: (Event) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var spots: [String: VenueSpot] = [:]
    @State private var position: MapCameraPosition = .automatic
    @State private var selectedPin: String?
    @State private var locating = false
    @State private var locationManager = CLLocationManager()

    /// Parties grouped by where their pin goes.
    private var pins: [PartyPin] {
        var groups: [String: PartyPin] = [:]
        for event in events {
            guard let spot = spots[event.id] else { continue }
            let id = String(format: "%.4f,%.4f", spot.latitude, spot.longitude)
            groups[id, default: PartyPin(id: id, spot: spot, events: [])].events.append(event)
        }
        return groups.values.map { pin in
            var pin = pin
            pin.events.sort { $0.date < $1.date }
            return pin
        }.sorted { $0.id < $1.id }
    }

    private var unplaced: Int { locating ? 0 : events.filter { spots[$0.id] == nil }.count }
    private var selected: PartyPin? { pins.first { $0.id == selectedPin } }

    var body: some View {
        Map(position: $position) {
            UserAnnotation()
            ForEach(pins) { pin in
                Annotation(pin.events[0].venue, coordinate: pin.spot.coordinate, anchor: .bottom) {
                    PartyPinView(pin: pin, selected: pin.id == selectedPin) {
                        UISelectionFeedbackGenerator().selectionChanged()
                        withAnimation(.snappy) {
                            selectedPin = pin.id
                            position = .camera(MapCamera(centerCoordinate: pin.spot.coordinate, distance: 6_000))
                        }
                    }
                }
                .annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .excludingAll))
        .mapControls {
            MapUserLocationButton()
            MapCompass()
            MapScaleView()
        }
        .safeAreaInset(edge: .top) { topBar }
        .safeAreaInset(edge: .bottom) { bottomPanel }
        .preferredColorScheme(.dark)
        .task { await placeEverything() }
    }

    // MARK: - Overlays

    private var topBar: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.brand(size: 17, weight: .semibold))
                    .foregroundStyle(Color.rvText)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("Close map")

            VStack(alignment: .leading, spacing: 2) {
                Text("PARTY MAP").font(.brand(size: 17, weight: .black)).foregroundStyle(Color.rvText)
                Text(subtitle).font(.brand(size: 13)).foregroundStyle(Color.rvTextMuted).lineLimit(1)
            }
            .padding(.horizontal, 16).frame(minHeight: 44)
            .glassEffect(.regular, in: Capsule())

            Spacer(minLength: 0)
            if locating { ProgressView().tint(.rvRed).frame(width: 44, height: 44).glassEffect(.regular, in: Circle()) }
        }
        .padding(.horizontal, 16).padding(.top, 6)
    }

    private var subtitle: String {
        let count = events.count == 1 ? "1 party" : "\(events.count) parties"
        if locating { return "Finding venues…" }
        return focusCity.map { "\(count) · near \(CityCatalog.canonical($0))" } ?? "\(count) everywhere"
    }

    @ViewBuilder private var bottomPanel: some View {
        if let pin = selected {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button { withAnimation(.snappy) { selectedPin = nil } } label: {
                        Image(systemName: "chevron.down")
                            .font(.brand(size: 15, weight: .semibold)).foregroundStyle(Color.rvText)
                            .frame(width: 44, height: 44)
                            .glassEffect(.regular.interactive(), in: Circle())
                    }
                    .accessibilityLabel("Hide party card")
                    if !pin.spot.exact {
                        Label("Approximate location", systemImage: "location.slash")
                            .font(.brand(size: 12, weight: .semibold)).foregroundStyle(Color.rvWarning)
                    }
                    Spacer()
                    Button { directions(to: pin) } label: {
                        Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(.brand(size: 14, weight: .semibold)).foregroundStyle(Color.rvText)
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .glassEffect(.regular.interactive(), in: Capsule())
                    }
                    .accessibilityHint("Opens Maps with directions to \(pin.events[0].venue)")
                }
                .padding(.horizontal, 18)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(pin.events) { event in
                            Button { onOpen(event) } label: {
                                PartyRowCard(event: event, isSaved: savedIDs.contains(event.id)) { onSave(event) }
                            }
                            .buttonStyle(.plain)
                            .containerRelativeFrame(.horizontal) { width, _ in
                                pin.events.count > 1 ? width - 56 : width - 36
                            }
                            .accessibilityHint("Opens the party")
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, 18)
                }
                .scrollTargetBehavior(.viewAligned)
            }
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if !locating {
            Text(events.isEmpty ? "No upcoming parties to show"
                 : unplaced > 0 ? "Tap a pin to see the party · \(unplaced) couldn't be placed"
                 : "Tap a pin to see the party")
                .font(.brand(size: 14, weight: .medium)).foregroundStyle(Color.rvText)
                .padding(.horizontal, 18).frame(minHeight: 44)
                .glassEffect(.regular, in: Capsule())
                .padding(.bottom, 8)
        }
    }

    // MARK: - Work

    /// Shows cached pins at once, frames the picked city, then looks up the rest one at a time.
    private func placeEverything() async {
        for event in events { if let hit = VenueLocator.cached(event) { spots[event.id] = hit } }
        if CLLocationManager().authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        if let focusCity, let centre = await VenueLocator.cityCentre(focusCity) {
            position = .region(MKCoordinateRegion(center: centre, span: .init(latitudeDelta: 0.35, longitudeDelta: 0.35)))
        }
        let missing = events.filter { spots[$0.id] == nil }
        guard !missing.isEmpty else { return }
        locating = true
        defer { locating = false }
        for event in missing {
            if Task.isCancelled { return }
            if let spot = await VenueLocator.locate(event) {
                withAnimation(.snappy) { spots[event.id] = spot }
            }
        }
    }

    private func directions(to pin: PartyPin) {
        let event = pin.events[0]
        if pin.spot.exact {
            let item = MKMapItem(location: CLLocation(latitude: pin.spot.latitude, longitude: pin.spot.longitude),
                                 address: nil)
            item.name = event.venue
            item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
        } else {
            // Only the city is known: let Maps search the venue by name.
            var parts = URLComponents(string: "https://maps.apple.com/")!
            parts.queryItems = [URLQueryItem(name: "daddr", value: "\(event.venue), \(CityCatalog.canonical(event.city))")]
            if let url = parts.url { openURL(url) }
        }
    }
}

// MARK: - Pin

struct PartyPin: Identifiable {
    let id: String
    let spot: VenueSpot
    var events: [Event]
}

private struct PartyPinView: View {
    let pin: PartyPin
    let selected: Bool
    let action: () -> Void

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE d"
        return f
    }()

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    PartyPoster(imageName: pin.events[0].imageName)
                        .frame(width: 46, height: 46)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(selected ? Color.white : Color.rvRed, lineWidth: 3))
                        .shadow(color: .rvRed.opacity(0.6), radius: selected ? 10 : 5)
                    if pin.events.count > 1 {
                        Text("\(pin.events.count)")
                            .font(.brand(size: 11, weight: .black)).foregroundStyle(.white)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(Circle().fill(Color.rvRed))
                            .overlay(Circle().strokeBorder(.black, lineWidth: 1.5))
                            .offset(x: 6, y: -6)
                    }
                }
                Image(systemName: "triangle.fill")
                    .font(.system(size: 10))
                    .rotationEffect(.degrees(180))
                    .foregroundStyle(selected ? Color.white : Color.rvRed)
                    .offset(y: -3)
                Text(Self.day.string(from: pin.events[0].date).uppercased())
                    .font(.brand(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.rvText)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.75)))
            }
            .scaleEffect(selected ? 1.18 : 1, anchor: .bottom)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pin.events.count > 1
                            ? "\(pin.events.count) parties at \(pin.events[0].venue)"
                            : "\(pin.events[0].name) at \(pin.events[0].venue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
