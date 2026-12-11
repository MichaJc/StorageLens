import Foundation
import CoreWLAN

/// Where a slow or broken connection is: Wi-Fi, router, name lookup or the internet.
/// Sends a few pings and one name lookup for apple.com; changes nothing.
public enum NetworkCheck {
    /// Average round trip in milliseconds and share of lost packets, from `ping` output.
    public static func ping(_ output: String) -> (ms: Double?, lost: Double?) {
        var ms: Double?, lost: Double?
        for line in output.split(separator: "\n") {
            if line.contains("packet loss"),
               let part = line.split(separator: ",").first(where: { $0.contains("packet loss") }) {
                lost = Double(part.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber || $0 == "." })
            }
            if line.contains("min/avg/max"), let values = line.split(separator: "=").last {
                let parts = values.split(separator: "/")
                if parts.count > 1 { ms = Double(parts[1]) }
            }
        }
        return (ms, lost)
    }

    public static func gateway(_ route: String) -> String? {
        route.split(separator: "\n").first { $0.contains("gateway:") }?
            .split(separator: ":", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    public static func wifi(rssi: Int, noise: Int, rate: Double) -> Insight {
        let margin = rssi - noise
        let weak = rssi < -70 || (noise != 0 && margin < 20)
        return Insight("Wi-Fi signal", weak ? "Weak" : rssi < -60 ? "Fair" : "Good",
                       note: "\(rssi) dBm, noise \(noise) dBm, link speed \(Int(rate)) Mbit/s."
                           + (weak ? " Move closer to the router or away from walls and other electronics." : ""),
                       status: weak ? .warning : .good, settings: "x-apple.systempreferences:com.apple.wifi-settings-extension")
    }

    static func line(_ title: String, _ result: (ms: Double?, lost: Double?), slow: Double, advice: String) -> Insight {
        guard let ms = result.ms else {
            // Many routers and some networks ignore pings, so silence alone is not proof of a fault.
            return Insight(title, "No answer", note: "It may ignore pings. " + advice, status: .unknown)
        }
        let lost = result.lost ?? 0
        let bad = ms > slow || lost >= 20
        return Insight(title, "\(Int(ms.rounded())) ms" + (lost > 0 ? ", \(Int(lost))% lost" : ""),
                       note: bad ? advice : "", status: bad ? .warning : .good)
    }

    static func run(_ host: String) -> (ms: Double?, lost: Double?) {
        ping(Probe.read("/sbin/ping", ["-c", "5", "-i", "0.3", "-t", "6", host], allowFailure: true) ?? "")
    }

    /// Milliseconds to resolve a name, or nil if it fails. macOS may answer from its cache.
    static func lookup(_ name: String) -> Double? {
        let start = Date()
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, nil, &result) == 0 else { return nil }
        freeaddrinfo(result)
        return Date().timeIntervalSince(start) * 1000
    }

    public static func check() -> [InsightSection] {
        var rows: [Insight] = []
        if let wlan = CWWiFiClient.shared().interface(), wlan.powerOn(), wlan.rssiValue() != 0 {
            rows.append(wifi(rssi: wlan.rssiValue(), noise: wlan.noiseMeasurement(), rate: wlan.transmitRate()))
        } else {
            rows.append(Insight("Wi-Fi", "Not in use or not readable"))
        }
        if let router = Probe.read("/sbin/route", ["-n", "get", "default"], allowFailure: true).flatMap(gateway) {
            rows.append(line("Your router", run(router), slow: 30, advice: "A slow router points to Wi-Fi or the router itself."))
        } else {
            rows.append(Insight("Your router", "None found", note: "The Mac has no network connection, or a VPN hides it.", status: .unknown))
        }
        if let ms = lookup("apple.com") {
            rows.append(Insight("Name lookup (DNS)", "\(Int(ms.rounded())) ms", status: ms > 500 ? .warning : .good))
        } else {
            rows.append(Insight("Name lookup (DNS)", "Failed", note: "Names cannot be turned into addresses.", status: .warning,
                                settings: "x-apple.systempreferences:com.apple.Network-Settings.extension"))
        }
        rows.append(line("Internet (apple.com)", run("apple.com"), slow: 150,
                         advice: "If the router is quick but this is slow, the problem is beyond your home network, or a VPN."))
        return [InsightSection("Connection", rows)]
    }
}
