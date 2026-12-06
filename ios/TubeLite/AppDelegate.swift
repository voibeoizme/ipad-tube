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
        NotificationCenter.default.addObserver(self, selector: #selector(accountChanged), name: .accountChanged, object: nil)
        Account.shared.check()
        return true
    }

    static var shared: AppDelegate { return UIApplication.shared.delegate as! AppDelegate }

    /// Dựng lại toàn bộ giao diện (sau khi đổi sáng/tối hoặc màu nhấn).
    func rebuild(selectedTab: Int) {
        RootController.shared?.closeWatch()
        Theme.applyAppearance()
        let root = RootController(selectedTab: selectedTab)
        window?.backgroundColor = Theme.bg
        window?.tintColor = Theme.accent
        window?.rootViewController = root
    }

    /// Đăng nhập / đăng xuất: dựng lại giao diện để trang chủ có (hoặc bỏ) mục của tài khoản.
    @objc private func accountChanged() {
        let tab = RootController.shared?.tabs.selectedIndex ?? 0
        rebuild(selectedTab: tab)
        if Account.shared.signedIn {
            RootController.shared?.tabs.selectedIndex = 0
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        Library.shared.flush()
        NotificationCenter.default.post(name: .appBackground, object: nil)
    }

    func applicationWillEnterForeground(_ application: UIApplication) {
        NotificationCenter.default.post(name: .appForeground, object: nil)
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        URLCache.shared.removeAllCachedResponses()
        Core.shared.call("clear_cache", ["keep": RootController.shared?.currentVideoId ?? ""]) { _ in }
    }
}

extension Notification.Name {
    static let appBackground = Notification.Name("tube.appBackground")
    static let appForeground = Notification.Name("tube.appForeground")
    static let libraryChanged = Notification.Name("tube.libraryChanged")
    static let volumeSettingChanged = Notification.Name("tube.volumeSettingChanged")
}

final class DarkNav: UINavigationController {
    override var preferredStatusBarStyle: UIStatusBarStyle { return Theme.dark ? .lightContent : .default }
}

