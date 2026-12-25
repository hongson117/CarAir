import Foundation
import CoreLocation

final class CarAirLogger {
    static let shared = CarAirLogger()
    static let didUpdateNotification = Notification.Name("CarAirNoJBLogUpdated")

    private let lock = NSLock()
    private var lines: [String] = []
    private let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    func log(_ tag: String, _ message: String) {
        let line = "[\(fmt.string(from: Date()))] [\(tag)] \(message)"
        print(line)
        lock.lock()
        lines.append(line)
        if lines.count > 400 { lines.removeFirst(lines.count - 400) }
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
        }
    }

    func fullText() -> String {
        lock.lock()
        defer { lock.unlock() }
        return lines.isEmpty ? "Chưa có log." : lines.joined(separator: "\n")
    }

    func clear() {
        lock.lock()
        lines.removeAll()
        lock.unlock()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didUpdateNotification, object: nil)
        }
    }
}

struct CarAirCertReport {
    let foundProfile: Bool
    let profileName: String
    let teamName: String
    let appIdentifier: String
    let expirationText: String
    let hasCarPlayMaps: Bool
    let hasCarPlayAudio: Bool
    let allCarPlayKeys: [String]
    let allEntitlementKeys: [String]
}

enum CarAirEntitlementInspector {
    static func inspectEmbeddedProvisioningProfile() -> CarAirCertReport {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: url),
              let latin = String(data: raw, encoding: .isoLatin1),
              let startRange = latin.range(of: "<?xml"),
              let endRange = latin.range(of: "</plist>") else {
            return CarAirCertReport(
                foundProfile: false,
                profileName: "Không tìm thấy embedded.mobileprovision",
                teamName: "Chưa ký hoặc ký không có profile",
                appIdentifier: Bundle.main.bundleIdentifier ?? "unknown",
                expirationText: "—",
                hasCarPlayMaps: false,
                hasCarPlayAudio: false,
                allCarPlayKeys: [],
                allEntitlementKeys: []
            )
        }

        let xmlString = String(latin[startRange.lowerBound..<endRange.upperBound])
        guard let xmlData = xmlString.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any] else {
            return CarAirCertReport(
                foundProfile: true,
                profileName: "Không đọc được XML profile",
                teamName: "—",
                appIdentifier: Bundle.main.bundleIdentifier ?? "unknown",
                expirationText: "—",
                hasCarPlayMaps: false,
                hasCarPlayAudio: false,
                allCarPlayKeys: [],
                allEntitlementKeys: []
            )
        }

        let name = plist["Name"] as? String ?? "—"
        let team = plist["TeamName"] as? String ?? "—"
        let expDate = plist["ExpirationDate"] as? Date
        let expFmt = DateFormatter()
        expFmt.dateFormat = "dd/MM/yyyy"
        let expText = expDate.map { expFmt.string(from: $0) } ?? "—"

        let ents = plist["Entitlements"] as? [String: Any] ?? [:]
        let appID = ents["application-identifier"] as? String ?? (Bundle.main.bundleIdentifier ?? "—")
        let keys = ents.keys.sorted()
        let carKeys = keys.filter { $0.lowercased().contains("carplay") }
        let hasMaps = (ents["com.apple.developer.carplay-maps"] as? Bool) == true
        let hasAudio = (ents["com.apple.developer.carplay-audio"] as? Bool) == true

        return CarAirCertReport(
            foundProfile: true,
            profileName: name,
            teamName: team,
            appIdentifier: appID,
            expirationText: expText,
            hasCarPlayMaps: hasMaps,
            hasCarPlayAudio: hasAudio,
            allCarPlayKeys: carKeys,
            allEntitlementKeys: keys
        )
    }
}

final class CarAirState: NSObject, CLLocationManagerDelegate {
    static let shared = CarAirState()
    static let didChangeNotification = Notification.Name("CarAirNoJBStateChanged")
    static let commandNotification = Notification.Name("CarAirNoJBCommand")

    var isCarPlayConnected: Bool = false { didSet { broadcast() } }
    var isSplitMode: Bool = true { didSet { broadcast() } }
    var splitRatio: CGFloat = 0.56 { didSet { broadcast() } }
    var isSwapped: Bool = false { didSet { broadcast() } }
    var currentURLString: String = "https://m.youtube.com" { didSet { broadcast() } }
    var adSkipEnabled: Bool = true { didSet { broadcast() } }
    var showSpeedBadge: Bool = false { didSet { broadcast() } }
    var currentSpeedKmh: Int = 0 { didSet { broadcast() } }
    var lastLocation: CLLocation?

    private let locManager = CLLocationManager()

    override init() {
        super.init()
        locManager.delegate = self
        locManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locManager.allowsBackgroundLocationUpdates = false
    }

    func startGPS() {
        let status = locManager.authorizationStatus
        if status == .notDetermined {
            locManager.requestWhenInUseAuthorization()
        }
        locManager.startUpdatingLocation()
    }

    func stopGPS() {
        locManager.stopUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        lastLocation = loc
        let mps = loc.speed
        let kmh = (mps >= 0.45) ? Int((mps * 3.6).rounded()) : 0
        if kmh != currentSpeedKmh {
            currentSpeedKmh = kmh
        }
    }

    func sendCommand(_ cmd: String, payload: String? = nil) {
        DispatchQueue.main.async {
            var info: [String: Any] = ["cmd": cmd]
            if let payload = payload { info["payload"] = payload }
            NotificationCenter.default.post(name: Self.commandNotification, object: nil, userInfo: info)
        }
    }

    private func broadcast() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }
}
