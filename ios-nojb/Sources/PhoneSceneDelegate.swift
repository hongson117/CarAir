import UIKit

final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let ws = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: ws)
        let nav = UINavigationController(rootViewController: MainPhoneViewController())
        nav.navigationBar.barStyle = .black
        nav.navigationBar.tintColor = UIColor(red: 0.12, green: 0.79, blue: 0.53, alpha: 1.0)
        win.rootViewController = nav
        win.makeKeyAndVisible()
        self.window = win
    }
}
