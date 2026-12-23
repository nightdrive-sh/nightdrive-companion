import Foundation

/// What the app keeps to tell the computers when this device comes to a place or leaves it (Nightdrive #5791): the
/// computers' places as they last gave them, on which side of each circle the device is, and the crossings no computer
/// or Hub has taken yet. The rules only; PlaceWatcher carries them out. Never where the device is.
struct PlaceWatchState: Codable, Equatable, Sendable {
    struct Computer: Codable, Equatable, Sendable {
        let machine: URL
        var answer: PlacesAnswer
    }

    struct Seen: Codable, Equatable, Sendable {
        var inside: Bool
        /// When the device last went out of the circle, Unix seconds; nil when it never did while watched
        var left: Int?
    }

    struct Waiting: Codable, Equatable, Sendable {
        let machine: URL
        let place: String
        let crossing: PlaceCrossing
    }

    /// iOS watches at most this many regions for an app
    static let most = 20

    /// The switch, off until the user turns it on
    var enabled = false
    /// The install's id, the same as for the notifications (PushState.device)
    var device = ""
    var computers: [Computer] = []
    /// By the circle's id
    var seen: [String: Seen] = [:]
    /// The latest crossing of each computer's place, until it is taken
    var waiting: [Waiting] = []
    /// The computers that think this device watches something: told once more when it no longer does
    var told: [URL] = []

    /// What a look at a circle came to
    enum Look: Equatable, Sendable {
        case same
        /// Where the device is, known for the first time: no crossing, but the computers' lists need it
        case first
        case crossed
    }

    /// The circles to watch, each once
    var circles: [PlaceCircle] {
        var out: [PlaceCircle] = []
        for case let c? in computers.flatMap({ $0.answer.places }).map(\.centre) where c.isValid && !out.contains(where: { $0.id == c.id }) {
            out.append(c)
        }
        return Array(out.prefix(Self.most))
    }

    func answer(of machine: URL) -> PlacesAnswer? { computers.first { $0.machine == machine }?.answer }

    /// Whether the device is at the place; nil: not known, or not watched
    func here(_ place: WatchedPlace) -> Bool? { place.centre.flatMap { seen[$0.id]?.inside } }

    /// iOS said on which side of a circle the device is, by a crossing or because it was asked. A side other than the
    /// last one is a crossing however it was learnt: one that iOS never told (the app was closed by the user, the
    /// phone off) is noticed the next time the app looks.
    mutating func saw(_ circle: String, inside: Bool, at now: Int) -> Look {
        guard enabled, circles.contains(where: { $0.id == circle }) else { return .same }
        guard let before = seen[circle] else {
            seen[circle] = Seen(inside: inside)
            return .first
        }
        guard before.inside != inside else { return .same }
        seen[circle] = Seen(inside: inside, left: inside ? before.left : now)
        let crossing = PlaceCrossing(event: inside ? .arrive : .leave, made: now, left: inside ? before.left : nil)
        for c in computers {
            for p in c.answer.places where p.centre?.id == circle {
                waiting.removeAll { $0.machine == c.machine && $0.place == p.place }
                waiting.append(Waiting(machine: c.machine, place: p.place, crossing: crossing))
            }
        }
        return .crossed
    }

    /// A computer's places as it has them now
    mutating func answered(_ machine: URL, _ answer: PlacesAnswer) {
        let old = self.answer(of: machine)
        if let i = computers.firstIndex(where: { $0.machine == machine }) {
            computers[i].answer = answer
        } else {
            computers.append(Computer(machine: machine, answer: answer))
        }
        // A crossing of a circle that is gone or has moved says nothing of the new one
        waiting.removeAll { w in
            guard w.machine == machine else { return false }
            let now = answer.places.first { $0.place == w.place }?.centre
            return now == nil || now?.id != old?.places.first { $0.place == w.place }?.centre?.id
        }
        prune()
    }

    /// The user set a place's circle around where the device is
    mutating func centred(_ machine: URL, _ place: String, _ circle: PlaceCircle) {
        guard enabled, var answer = answer(of: machine) else { return }
        if let i = answer.places.firstIndex(where: { $0.place == place }) {
            answer.places[i].centre = circle
        } else {
            answer.places.append(WatchedPlace(place: place, centre: circle))
        }
        answered(machine, answer)
        seen[circle.id] = Seen(inside: true, left: seen[circle.id]?.left)
    }

    /// Only these computers are the app's now
    mutating func keep(_ machines: [URL]) {
        computers.removeAll { !machines.contains($0.machine) }
        waiting.removeAll { !machines.contains($0.machine) }
        prune()
    }

    /// Nothing is watched any more (the switch, or iOS's permission): only whom to tell so is kept
    mutating func stop() {
        computers = []
        seen = [:]
        waiting = []
    }

    /// What a computer is told that this device watches there. nil: don't tell now, as iOS hasn't yet said on which
    /// side of any circle the device is, and an empty list would say it watches nothing.
    func list(for machine: URL) -> [PlaceHere]? {
        guard enabled, let places = answer(of: machine)?.places else { return [] }
        let ids = Set(circles.map(\.id))
        let watched = places.filter { $0.centre.map { ids.contains($0.id) } ?? false }
        let known = watched.compactMap { p in here(p).map { PlaceHere(place: p.place, here: $0) } }
        return known.isEmpty && !watched.isEmpty ? nil : known
    }

    private mutating func prune() {
        let ids = Set(computers.flatMap { $0.answer.places }.compactMap { $0.centre?.id })
        seen = seen.filter { ids.contains($0.key) }
    }
}

/// A row of `POST /api/places/watch`
struct PlaceHere: Codable, Equatable, Sendable {
    let place: String
    let here: Bool
}
