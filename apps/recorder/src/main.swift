import UIKit

final class VinchamTabController: UITabBarController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let vcs: [UIViewController] = [
            HomeViewController(),
            LibraryViewController(),
            MicViewController(),
            SettingsViewController(),
        ]
        let titles = [L10n.t("录音"), L10n.t("录音库"), L10n.t("麦克风"), L10n.t("设置")]
        let icons = ["waveform", "list.bullet.rectangle", "mic", "gearshape"]
        for (i, vc) in vcs.enumerated() {
            vc.tabBarItem = UITabBarItem(title: titles[i], image: UIImage(systemName: icons[i]), tag: i)
        }
        viewControllers = vcs

        let ap = UITabBarAppearance()
        ap.configureWithOpaqueBackground()
        ap.backgroundColor = Theme.bg
        ap.shadowColor = Theme.line
        let item = ap.stackedLayoutAppearance
        item.selected.iconColor = .white
        item.selected.titleTextAttributes = [.foregroundColor: UIColor.white]
        item.normal.iconColor = Theme.faint
        item.normal.titleTextAttributes = [.foregroundColor: Theme.faint]
        tabBar.standardAppearance = ap
        tabBar.scrollEdgeAppearance = ap
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        w.overrideUserInterfaceStyle = .dark
        w.backgroundColor = Theme.bg
        w.rootViewController = VinchamTabController()
        w.makeKeyAndVisible()
        window = w
    }
}

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        RecorderEngine.shared.onStateChange = {
            NotificationCenter.default.post(name: .engineStateChanged, object: nil)
        }
        Prefs.applyToEngine()
        // Bring the remote-control endpoint up with the app: the whole point is
        // that a model elsewhere can drive the recorder without anyone tapping
        // the iPhone first.
        // Bring the endpoint up slightly after launch: activating the audio
        // session during didFinishLaunching races with the system's own session
        // setup and can fail, which would leave the listener dead.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            if Prefs.mcpAutoStart {
                _ = MCPServer.shared.start { err in
                    if let err = err { NSLog("Vincham MCP start failed: %@", err) }
                }
            }
            if Prefs.keepAlive {
                if let err = BackgroundKeeper.shared.start() {
                    NSLog("Vincham keepalive failed: %@", err)
                }
            }
        }
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
