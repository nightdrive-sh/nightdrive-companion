import Foundation

/// The circle around a place that this device watches (Nightdrive's protocol.md › Places): its centre and radius in
/// metres, set on the computer or with "Set to where I am now".
struct PlaceCircle: Codable, Hashable, Sendable {
    let lat: Double
    let lon: Double
    let radius: Double

    /// The region's name in iOS. Made of the circle itself, so two computers' same circle is one region, and a circle
    /// that moved is another one, of which nothing is known yet
    var id: String { String(format: "%.6f,%.6f,%.0f", lat, lon, radius) }

    /// A computer's answer is not taken on trust: a circle is watched only in the sizes Nightdrive itself allows
    /// (places.py), so none is so small or large that a crossing tells more than coming to a place and leaving it
    var isValid: Bool { (-90...90).contains(lat) && (-180...180).contains(lon) && (50...5000).contains(radius) }
}

struct WatchedPlace: Codable, Equatable, Sendable {
    let place: String
    /// nil: the place has no circle, so it isn't watched
    var centre: PlaceCircle?
}

/// A computer's answer to `GET /api/places`, kept for the background
struct PlacesAnswer: Codable, Equatable, Sendable {
    /// The computer's name on the Hub
    var host: String
    /// The id of the computer's Hub; nil without one
    var hub: String?
    var places: [WatchedPlace]
    /// What a crossing left on the Hub is signed with (PlacesOnHub); nil from a computer that doesn't give one, for
    /// which nothing is left there
    var key: String?

    /// A Nightdrive before #5790: nothing to watch
    static let none = PlacesAnswer(host: "", hub: nil, places: [])
}

/// This device came to a place or left it
struct PlaceCrossing: Codable, Equatable, Sendable {
    enum Event: String, Codable, Sendable { case arrive, leave }
    let event: Event
    /// When it happened, Unix seconds
    let made: Int
    /// On an arrival: when the device last went out, if it knows
    var left: Int?
}
