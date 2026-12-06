import SwiftUI
import UserNotifications

@main
struct GlassHTMLStudioApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environmentObject(appDelegate.library)
                .onOpenURL { url in appDelegate.library.handleOpenedURL(url) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { appDelegate.library.reload() }
        }
    }
}

/// Owns the shared library and routes notification taps back to the document that scheduled them.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let library = LibraryModel()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let identifier = response.notification.request.identifier
        guard let id = ReminderRequest.documentID(fromNotificationIdentifier: identifier) else { return }
        await MainActor.run { self.library.openDocument(id) }
    }
}
