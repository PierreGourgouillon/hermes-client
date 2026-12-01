import HermesAPI
import HermesChat
import HermesSecurity
import SwiftUI
import UserNotifications

#if os(iOS)
    import UIKit
#else
    import AppKit
#endif

/// Receives what the system sends the app rather than a window: the push token, and the notifications shown
/// or tapped. Owns the app-wide `AppLinkRouter` and `PushRegistration`, which `HermesApp` puts in the
/// environment of every window.
@MainActor
final class AppDelegate: NSObject {
    let router = AppLinkRouter()
    /// `nil` when the build has no push entitlement (built without `TUIST_PUSH_NOTIFICATIONS`).
    let push = PushRegistration.forThisApp()

    private func didRegister(deviceToken: Data) {
        guard let push else { return }
        Task { await push.didRegister(deviceToken: deviceToken) }
    }

    private func refreshPush() {
        guard let push else { return }
        Task { await push.refresh() }
    }

    /// A tapped notification: a window takes the link from the router. On macOS with no window open, the
    /// link goes through the app's URL scheme instead, which opens a window for it.
    fileprivate func open(_ link: AppLink) {
        #if os(macOS)
            NSApplication.shared.activate()
            let hasWindow = router.hasWindow
                || NSApplication.shared.windows.contains { $0.isVisible && $0.canBecomeMain }
            guard hasWindow else {
                NSWorkspace.shared.open(
                    [link.url], withApplicationAt: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        #endif
        router.open(link)
    }
}

#if os(iOS)
    extension AppDelegate: UIApplicationDelegate {
        func application(
            _ application: UIApplication,
            didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
        ) -> Bool {
            // Before launching ends, so that the tap that launched the app is not lost.
            UNUserNotificationCenter.current().delegate = self
            refreshPush()
            return true
        }

        func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
            didRegister(deviceToken: deviceToken)
        }

        func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
            push?.didFailToRegister(error)
        }
    }
#else
    extension AppDelegate: NSApplicationDelegate {
        func applicationWillFinishLaunching(_ notification: Notification) {
            // Before launching ends, so that the tap that launched the app is not lost.
            UNUserNotificationCenter.current().delegate = self
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            refreshPush()
        }

        func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
            didRegister(deviceToken: deviceToken)
        }

        func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
            push?.didFailToRegister(error)
        }
    }
#endif

extension AppDelegate: UNUserNotificationCenterDelegate {
    // Both run on the main actor, like the rest of the delegate: the system's completion handler is then
    // called on the main thread too, which UIKit expects after a tap.

    /// A notification while the app is in front: no banner when a window shows its conversation.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let link = AppLink(notificationUserInfo: notification.request.content.userInfo)
        // The windows reload what they show: a Run that just ended joins its task.
        router.noteNotificationReceived()
        return router.shouldPresentNotification(for: link) ? [.banner, .sound, .list] : []
    }

    /// A tapped notification opens its conversation, also when it launched the app.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
            let link = AppLink(notificationUserInfo: response.notification.request.content.userInfo)
        else { return }
        open(link)
    }
}

extension PushRegistration {
    /// The registration of this build, or `nil` when it cannot receive pushes: only a build made with
    /// `TUIST_PUSH_NOTIFICATIONS` has the entitlement and the `HermesAPSEnvironment` Info.plist key.
    @MainActor
    static func forThisApp() -> PushRegistration? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "HermesAPSEnvironment") as? String,
            let environment = PushEnvironment(apsEnvironment: value)
        else { return nil }
        let settings = UserDefaultsSettingsStorage()
        let secrets = KeychainSecretStore()
        #if os(macOS)
            let platform = DevicePlatform.macos
        #else
            let platform = DevicePlatform.ios
        #endif
        return PushRegistration(
            platform: platform,
            environment: environment,
            storage: UserDefaultsPushRegistrationStorage(),
            authorizer: SystemNotificationAuthorizer(),
            registrar: SystemRemoteNotificationRegistrar(),
            // Read when needed: the settings are saved by whichever window edits them.
            currentSidecarURL: { settings.load()?.sidecarURL },
            makeClient: { url in
                guard let key = try? secrets.read(account: AppState.apiKeyAccount), !key.isEmpty else { return nil }
                return SidecarClient(configuration: HermesClientConfiguration(baseURL: url, apiKey: key))
            }
        )
    }
}

/// The system's notification permission.
private struct SystemNotificationAuthorizer: NotificationAuthorizing {
    func authorization() async -> NotificationAuthorization {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional:
            .authorized
        case .denied:
            .denied
        case .notDetermined:
            .notDetermined
        #if os(iOS)
            case .ephemeral:
                .authorized
        #endif
        @unknown default:
            .denied
        }
    }

    func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }
}

/// Asks the system for the push token, which arrives in the app delegate.
private struct SystemRemoteNotificationRegistrar: RemoteNotificationRegistering {
    func registerForRemoteNotifications() {
        #if os(iOS)
            UIApplication.shared.registerForRemoteNotifications()
        #else
            NSApplication.shared.registerForRemoteNotifications()
        #endif
    }
}

extension EnvironmentValues {
    /// The app's push registration, `nil` when the build cannot receive pushes.
    @Entry var pushRegistration: PushRegistration?
}
