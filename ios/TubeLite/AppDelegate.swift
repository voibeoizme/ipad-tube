import UIKit
import AVFoundation

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Core.shared.start()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)
        Theme.applyAppearance()

        let tabs = UITabBarController()
        tabs.viewControllers = [
            nav(HomeController(), title: "Trang chủ", icon: Icons.home()),
            nav(SearchController(), title: "Tìm kiếm", icon: Icons.search()),
            nav(SubscriptionsController(), title: "Kênh", icon: Icons.people()),
            nav(LibraryController(), title: "Thư viện", icon: Icons.library()),
        ]
        tabs.tabBar.barStyle = .black
        tabs.tabBar.tintColor = Theme.accent

        let w = UIWindow(frame: UIScreen.main.bounds)
        w.backgroundColor = Theme.bg
        w.tintColor = Theme.accent
        w.rootViewController = tabs
        w.makeKeyAndVisible()
        window = w
        return true
    }

    private func nav(_ vc: UIViewController, title: String, icon: UIImage) -> UINavigationController {
        vc.title = title
        let n = DarkNav(rootViewController: vc)
        n.tabBarItem = UITabBarItem(title: title, image: icon, selectedImage: nil)
        return n
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        NotificationCenter.default.post(name: .appBackground, object: nil)
    }

    func applicationWillEnterForeground(_ application: UIApplication) {
        NotificationCenter.default.post(name: .appForeground, object: nil)
    }
}

extension Notification.Name {
    static let appBackground = Notification.Name("tube.appBackground")
    static let appForeground = Notification.Name("tube.appForeground")
    static let libraryChanged = Notification.Name("tube.libraryChanged")
}

final class DarkNav: UINavigationController {
    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }
}

enum Theme {
    static let bg = UIColor(white: 0.06, alpha: 1)
    static let card = UIColor(white: 0.13, alpha: 1)
    static let line = UIColor(white: 0.2, alpha: 1)
    static let text = UIColor(white: 0.95, alpha: 1)
    static let sub = UIColor(white: 0.62, alpha: 1)
    static let accent = UIColor(red: 1.0, green: 0.36, blue: 0.29, alpha: 1)

    static func applyAppearance() {
        let nb = UINavigationBar.appearance()
        nb.barStyle = .black
        nb.isTranslucent = false
        nb.barTintColor = UIColor(white: 0.09, alpha: 1)
        nb.tintColor = accent
        nb.titleTextAttributes = [.foregroundColor: text]
        nb.largeTitleTextAttributes = [.foregroundColor: text]
        UITabBar.appearance().barTintColor = UIColor(white: 0.09, alpha: 1)
        UITableView.appearance().backgroundColor = bg
        UITableViewCell.appearance().backgroundColor = card
        UISearchBar.appearance().barStyle = .black
        UISegmentedControl.appearance().tintColor = accent
    }
}
