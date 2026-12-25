import UIKit
import AVFoundation

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        configureAudioSession()
        CarAirLogger.shared.log("BOOT", "CarAir NoJB v1.0.0 launched (iOS \(UIDevice.current.systemVersion), model=\(UIDevice.current.model))")
        let report = CarAirEntitlementInspector.inspectEmbeddedProvisioningProfile()
        CarAirLogger.shared.log("CERT", "Profile=\(report.profileName) | Team=\(report.teamName) | carplay-maps=\(report.hasCarPlayMaps) | carplay-audio=\(report.hasCarPlayAudio)")
        return true
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            CarAirLogger.shared.log("AUDIO", "AVAudioSession setup warning: \(error.localizedDescription)")
        }
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if connectingSceneSession.role == .carTemplateApplication {
            CarAirLogger.shared.log("CARPLAY", "System requested CPTemplateApplicationScene connection!")
            let cfg = UISceneConfiguration(name: "CarAirCarPlayConfig", sessionRole: connectingSceneSession.role)
            cfg.delegateClass = CarPlaySceneDelegate.self
            return cfg
        }
        let cfg = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        cfg.delegateClass = PhoneSceneDelegate.self
        return cfg
    }
}
