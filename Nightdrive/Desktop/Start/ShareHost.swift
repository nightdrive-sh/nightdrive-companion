import Foundation

/// Where the app may connect for the computer's screen (#5623, the audit's L5). /api/vnc/start names a host and port
/// and a password made for this start; the app takes the computer at its word only for the computer itself: its own
/// name (the address the app reaches it at), or a Tailscale address (100.64.0.0/10, fd7a:115c:a1e0::/48), which is
/// what Companion hands out (Nightdrive's config/companion/lib/vncshare.py: the computer's tailnet IPv4). Loopback only
/// when the computer is on loopback itself (the simulator's tests, tools/desktop-sim.sh). Anything else (a LAN's
/// machine, a host on the internet) would get the start's password and the user's taps and keys: refused.
enum ShareHost {
    static func allowed(_ host: String, machine: URL) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty, let own = machine.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        else { return false }
        if host == own { return true }
        if let v4 = ipv4(host) { return (v4[0] == 100 && (64...127).contains(v4[1])) || (v4[0] == 127 && isLoopback(own)) }
        if let v6 = ipv6(host) {
            return Array(v6.prefix(6)) == [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0] || (host == "::1" && isLoopback(own))
        }
        return host == "localhost" && isLoopback(own)
    }

    static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || ipv4(host)?.first == 127
    }

    /// A dotted IPv4 address's four bytes: inet_pton takes only the plain form (no 0x, no octal, no short forms)
    static func ipv4(_ s: String) -> [UInt8]? {
        var a = in_addr()
        guard inet_pton(AF_INET, s, &a) == 1 else { return nil }
        return withUnsafeBytes(of: &a) { Array($0) }
    }

    static func ipv6(_ s: String) -> [UInt8]? {
        var a = in6_addr()
        guard inet_pton(AF_INET6, s, &a) == 1 else { return nil }
        return withUnsafeBytes(of: &a) { Array($0) }
    }
}
