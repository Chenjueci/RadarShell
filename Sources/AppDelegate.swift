import UIKit

/// 纯代码入口：不使用 Storyboard，横屏锁定，交给 RadarViewController。
/// 注意：Info.plist 里没有 UIApplicationSceneManifest，所以继续走 window 这条老路径，
/// 在 iOS 15+ 上仍然有效（只是不会有多场景/分屏）。
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.backgroundColor = .black
        w.rootViewController = RadarViewController()
        w.makeKeyAndVisible()
        window = w
        return true
    }

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        return .landscape
    }
}