import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        w.backgroundColor = WTTheme.bg
        w.rootViewController = MainViewController()
        w.makeKeyAndVisible()
        window = w

        let info = Bundle.main.infoDictionary
        let ver = (info?["CFBundleShortVersionString"] as? String) ?? "?"
        let build = (info?["CFBundleVersion"] as? String) ?? "?"
        LogStore.shared.append(.deviceWeb, level: "ok",
                               "[APP] WebTest \(ver)(\(build)) launch · \(UIDevice.current.model) iOS \(UIDevice.current.systemVersion) · bundle \(Bundle.main.bundleIdentifier ?? "?")")
        ServerClient.shared.start()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        LogStore.shared.append(.deviceWeb, level: "info", "[APP] scene active")
    }

    func sceneWillResignActive(_ scene: UIScene) {
        LogStore.shared.append(.deviceWeb, level: "info", "[APP] scene resign active")
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        LogStore.shared.append(.deviceWeb, level: "warn", "[APP] scene background (WKWebView JS may be suspended)")
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        LogStore.shared.append(.deviceWeb, level: "info", "[APP] scene foreground")
    }
}
