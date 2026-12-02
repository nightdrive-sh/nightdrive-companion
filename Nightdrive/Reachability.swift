import Foundation

/// Whether a computer's Companion or the Hub answers, each on its own: with the computer off the Hub still carries
/// Tasks, and the other way round. Any answer from a computer counts (its page, or Companion's refusal); the Hub must
/// answer as a Hub (/v1/info).
enum Reachability: Equatable {
    case checking
    case yes
    case no(String)

    static let timeout: TimeInterval = 6

    static func computer(_ url: URL) async -> Reachability {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = "HEAD"
        do {
            _ = try await URLSession.shared.data(for: req)
            return .yes
        } catch {
            return .no(error.localizedDescription)
        }
    }

    static func hub(_ url: URL) async -> Reachability {
        do {
            _ = try await HubClient(base: url).info()
            return .yes
        } catch {
            return .no(HubEngine.describe(error))
        }
    }
}
