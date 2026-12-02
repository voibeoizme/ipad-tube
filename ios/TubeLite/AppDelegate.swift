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
        let w = UIWindow(frame: UIScreen.main.bounds)
        window = w
        rebuild(selectedTab: 0)
        w.makeKeyAndVisible()
        return true
    }

    static var shared: AppDelegate { return UIApplication.shared.delegate as! AppDelegate }

    /// Dựng lại toàn bộ giao diện (sau khi đổi sáng/tối hoặc màu nhấn).
    func rebuild(selectedTab: Int) {
        Theme.applyAppearance()
        let tabs = UITabBarController()
        tabs.viewControllers = [
            nav(HomeController(), title: "Trang chủ", icon: Icons.home()),
            nav(ShortsController(), title: "Shorts", icon: Icons.shorts()),
            nav(SearchController(), title: "Tìm kiếm", icon: Icons.search()),
            nav(SubscriptionsController(), title: "Kênh", icon: Icons.people()),
            nav(LibraryController(), title: "Thư viện", icon: Icons.library()),
        ]
        tabs.selectedIndex = selectedTab
        window?.backgroundColor = Theme.bg
        window?.tintColor = Theme.accent
        window?.rootViewController = tabs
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
    override var preferredStatusBarStyle: UIStatusBarStyle { return Theme.dark ? .lightContent : .default }
}

