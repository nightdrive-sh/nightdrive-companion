import Foundation

/// What the Desktop view asks the computer for (Nightdrive #4364's contract, #4396): Mirror shares one of its own
/// screens as before, Extend has it make a new screen of this device's size and share that one. Foundation only, so
/// it is also a package of its own for its tests (Package.swift, Tests/DesktopStartTests).
///
///     POST /api/vnc/start {output?}                              mirror (mode left out: a Nightdrive before #4364 knows it)
///     POST /api/vnc/start {mode: "extend", width, height, scale}  extend: the device's pixels and its screen's scale
enum DesktopMode: String, CaseIterable, Sendable {
    case mirror
    case extend

    /// The last one picked, for the next time the view opens
    static let key = "desktop.mode"

    static func remembered(_ defaults: UserDefaults = .standard) -> DesktopMode {
        defaults.string(forKey: key).flatMap(DesktopMode.init(rawValue:)) ?? .mirror
    }

    func remember(_ defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.key)
    }
}

/// One start's request: the mode and what it needs
struct DesktopStart: Equatable, Sendable {
    var mode: DesktopMode
    /// Mirror's screen (the computer's choice when nil)
    var output: String?
    /// Extend's screen in pixels, and the device's scale (UIScreen's: 2 on an iPad, 3 on most iPhones)
    var width = 0
    var height = 0
    var scale = 1

    static func mirror(output: String? = nil) -> DesktopStart { DesktopStart(mode: .mirror, output: output) }

    /// Extend at a view `points` big on a screen of `scale`: whole points, an even number of them each way, so the
    /// computer's screen at that scale has whole logical pixels too (Hyprland refuses a scale that doesn't divide the
    /// size) and the picture fills the view with no edge to letterbox.
    static func extend(points: CGSize, scale: CGFloat) -> DesktopStart {
        let s = max(1, Int(scale.rounded()))
        func even(_ v: CGFloat) -> Int { max(2, Int(v) / 2 * 2) }
        return DesktopStart(mode: .extend, width: even(points.width) * s, height: even(points.height) * s, scale: s)
    }

    /// The JSON body. Mirror's is as it was before modes, so a computer without them answers it the same.
    var body: [String: Any] {
        switch mode {
        case .mirror:
            return output.map { ["output": $0] } ?? [:]
        case .extend:
            return ["mode": "extend", "width": width, "height": height, "scale": scale]
        }
    }

    /// Whether extend's answer is a mirror's after all: a Nightdrive before #4364 reads no mode and shares one of its
    /// own screens, which are what `outputs` lists. Extend's screen is a new, virtual one (HEADLESS-n, which the desk's
    /// list leaves out), and an answer that says `mode: "extend"` is taken at its word.
    static func mirrored(answer: Data, output: String, outputs: [String]) -> Bool {
        let o = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any]
        if o?["mode"] as? String == DesktopMode.extend.rawValue { return false }
        return outputs.contains(output)
    }

    func json() throws -> Data {
        try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}
