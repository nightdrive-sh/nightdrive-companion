import Foundation

/// A computer's side of the places (Nightdrive's protocol.md › Places)
protocol PlaceComputer: Sendable {
    /// Its places and their circles; nil when it doesn't answer, or not with them
    func places(_ machine: URL) async -> PlacesAnswer?
    /// What this device watches there from now on, in place of its last list → whether it was taken
    func watch(_ machine: URL, device: String, name: String, _ places: [PlaceHere]) async -> Bool
    func event(_ machine: URL, device: String, place: String, _ crossing: PlaceCrossing) async -> PlaceReply
    /// A place's circle set around this position → the circle, with the computer's radius
    func centre(_ machine: URL, place: String, lat: Double, lon: Double) async throws -> PlaceCircle
}

/// What became of a crossing sent to the computer
enum PlaceReply: Equatable, Sendable {
    case taken
    /// It never will be (400): sent again it would be refused again
    case refused(String)
    /// The place is gone there, or has no circle: its list is asked again
    case gone
    /// Nothing, or no word on the crossing itself (5xx, tailscale serve's 502, a refusal at the door): tried again,
    /// or left on the Hub
    case noAnswer
}

/// Why a circle wasn't set, in words for the user
struct PlaceProblem: Error, Equatable {
    let words: String
}

struct HTTPPlaceComputer: PlaceComputer {
    /// iOS gives a crossing in the background about half a minute, and the Hub needs its share
    static let timeout: TimeInterval = 8

    let session: URLSession

    func places(_ machine: URL) async -> PlacesAnswer? {
        let req = URLRequest(url: machine.appending(path: "api/places"), cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: Self.timeout)
        guard let (status, data) = await load(req) else { return nil }
        if status == 404 { return PlacesAnswer.none }
        return status == 200 ? try? JSONDecoder().decode(PlacesAnswer.self, from: data) : nil
    }

    func watch(_ machine: URL, device: String, name: String, _ places: [PlaceHere]) async -> Bool {
        struct Body: Encodable { let device, name: String; let places: [PlaceHere] }
        return await load(post(machine, "watch", Body(device: device, name: name, places: places)))?.0 == 200
    }

    func event(_ machine: URL, device: String, place: String, _ crossing: PlaceCrossing) async -> PlaceReply {
        struct Body: Encodable { let device, place, event: String; let made: Int; let left: Int? }
        let body = Body(device: device, place: place, event: crossing.event.rawValue, made: crossing.made, left: crossing.left)
        guard let (status, data) = await load(post(machine, "event", body)) else { return .noAnswer }
        switch status {
        case 200: return .taken
        case 400: return .refused(Self.why(data) ?? "The computer answered 400")
        case 404: return .gone
        default: return .noAnswer
        }
    }

    func centre(_ machine: URL, place: String, lat: Double, lon: Double) async throws -> PlaceCircle {
        struct Body: Encodable { let place: String; let lat, lon: Double }
        struct Answer: Decodable { let centre: PlaceCircle }
        guard let (status, data) = await load(post(machine, "centre", Body(place: place, lat: lat, lon: lon))) else {
            throw PlaceProblem(words: "The computer didn't answer.")
        }
        guard status == 200, let circle = try? JSONDecoder().decode(Answer.self, from: data).centre else {
            throw PlaceProblem(words: Self.why(data) ?? "The computer answered \(status).")
        }
        return circle
    }

    private static func why(_ data: Data) -> String? {
        struct Answer: Decodable { let error: String }
        return try? JSONDecoder().decode(Answer.self, from: data).error
    }

    /// `X-Companion` is the app's own, as for its notifications (HTTPComputer)
    private func post(_ machine: URL, _ what: String, _ body: some Encodable) -> URLRequest {
        var req = URLRequest(url: machine.appending(path: "api/places/\(what)"), timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "X-Companion")
        req.httpBody = try? JSONEncoder().encode(body)
        return req
    }

    private func load(_ req: URLRequest) async -> (Int, Data)? {
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, data)
    }
}
