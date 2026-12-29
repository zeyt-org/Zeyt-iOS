import SwiftUI
import UIKit

/// The iPhone app: launch, the delegate for push tokens and calls, and the SwiftUI root.
@main struct PairxApp: App {
    @UIApplicationDelegateAdaptor(PairxAppDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup {
            AppRoot()
                // Invite links: zeyt.me/join/<code> (Universal Links) or the same address from another app.
                .onOpenURL { AppLinks.shared.open($0) }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { AppLinks.shared.open(url) }
                }
        }
    }
}
/// The push token and the start of calls arrive here; everything else is SwiftUI.
final class PairxAppDelegate: NSObject, UIApplicationDelegate {
    /// CallKit and the VoIP push registry before anything else: a push that woke the app must find them.
    /// The notification centre's delegate too: the tap that launched the app goes to it only if it is set by now.
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            // «Файлы» decide first whether keys in the keychain are an earlier install's (FilesEarlier): the app's own
            // defaults are read before this launch writes anything to them.
            _ = FilesSetup.shared
            // The way to the server first (directly or through Cloudflare): the first requests wait for it instead of hanging.
            ServerRouteMonitor.shared.start()
            CallCenter.shared.launch(); AppNotifications.shared.listen()
            // «Файлы»: news from the person's other devices in the background (UI/Files/FilesSync.swift).
            FilesSync.start()
            FilesPush.shared.start()
        }
        return true
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in AppNotifications.shared.received(token: deviceToken) }
    }
    /// The background uploads of the media storage finished while the app was not running (MediaUploads).
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        MediaUploads.shared.handleEvents(for: identifier, completion: completionHandler)
        if identifier == MediaUploads.identifier { ChatRuntime.shared.uploadsFinished() }
    }
    /// A silent sealed push: a chat read on another phone takes its notifications off this one.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await AppNotifications.shared.receivedSilent(userInfo)
        return .noData
    }
}
