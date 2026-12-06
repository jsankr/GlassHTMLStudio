import Foundation
import UserNotifications

/// Schedules local notifications requested by HTML documents ("Reminders from your HTML files").
@MainActor
final class ReminderCenter {
    static let shared = ReminderCenter()
    private let center = UNUserNotificationCenter.current()

    struct Pending: Identifiable, Hashable {
        let id: String          // reminder id as given by the document
        let identifier: String  // notification identifier
        let title: String
        let body: String
        let nextFire: Date?
        let repeats: Bool
    }

    /// Asks for permission the first time; throws a readable error if notifications are off.
    func ensureAuthorized() async throws {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return
        case .notDetermined:
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            if !granted { throw BridgeError.denied("Notifications were not allowed.") }
        default:
            throw BridgeError.denied("Notifications are turned off for Glass HTML Studio in iOS Settings.")
        }
    }

    @discardableResult
    func schedule(_ reminder: ReminderRequest, for document: DocumentMeta) async throws -> Date? {
        try await ensureAuthorized()
        let identifier = ReminderRequest.notificationIdentifier(documentID: document.id, reminderID: reminder.id)
        let all = await center.pendingNotificationRequests()
        let prefix = Self.prefix(for: document.id)
        let mine = all.filter { $0.identifier.hasPrefix(prefix) }
        let replacing = all.contains { $0.identifier == identifier }
        if !replacing {
            guard mine.count < ReminderRequest.maxPerDocument else {
                throw BridgeError.limit("This document already has \(ReminderRequest.maxPerDocument) reminders scheduled.")
            }
            guard all.count < ReminderRequest.maxTotal else {
                throw BridgeError.limit("Too many reminders are scheduled. Cancel some in Settings.")
            }
        }

        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.subtitle = document.name
        content.sound = .default
        content.threadIdentifier = document.id.uuidString
        content.userInfo = ["documentID": document.id.uuidString, "reminderID": reminder.id]

        let calendar = Calendar.current
        let trigger: UNNotificationTrigger
        switch reminder.repeats {
        case .none:
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, reminder.fireDate.timeIntervalSinceNow), repeats: false)
        case .daily:
            trigger = UNCalendarNotificationTrigger(dateMatching: calendar.dateComponents([.hour, .minute, .second], from: reminder.fireDate), repeats: true)
        case .weekly:
            trigger = UNCalendarNotificationTrigger(dateMatching: calendar.dateComponents([.weekday, .hour, .minute, .second], from: reminder.fireDate), repeats: true)
        }
        try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        return Self.nextDate(trigger)
    }

    func pending(for documentID: UUID) async -> [Pending] {
        let prefix = Self.prefix(for: documentID)
        return await center.pendingNotificationRequests()
            .filter { $0.identifier.hasPrefix(prefix) }
            .map { r in
                Pending(id: String(r.identifier.dropFirst(prefix.count)), identifier: r.identifier, title: r.content.title,
                        body: r.content.body, nextFire: r.trigger.flatMap(Self.nextDate), repeats: r.trigger?.repeats ?? false)
            }
            .sorted { ($0.nextFire ?? .distantFuture) < ($1.nextFire ?? .distantFuture) }
    }

    func allPendingCount() async -> Int {
        await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix("glass.") }.count
    }

    func cancel(reminderID: String, for documentID: UUID) {
        center.removePendingNotificationRequests(withIdentifiers: [ReminderRequest.notificationIdentifier(documentID: documentID, reminderID: reminderID)])
    }

    func cancelAll(for documentID: UUID) async {
        let ids = await pending(for: documentID).map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    func cancelEverything() async {
        let ids = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("glass.") }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    private static func prefix(for id: UUID) -> String { "glass.\(id.uuidString.lowercased())." }

    private static func nextDate(_ trigger: UNNotificationTrigger) -> Date? {
        (trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate() ?? (trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
    }
}

/// Performs `GlassStudio.localFetch()` requests natively: only to local-network hosts, no cookies,
/// redirects allowed only while they stay local, response size capped.
enum LocalFetcher {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    static func perform(_ request: LocalFetchRequest) async throws -> [String: Any] {
        var r = URLRequest(url: request.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: request.timeout)
        r.httpMethod = request.method
        r.httpShouldHandleCookies = false
        for (k, v) in request.headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = request.body
        let (data, response) = try await session.data(for: r, delegate: LocalRedirectGuard())
        guard data.count <= LocalFetchRequest.maxResponseBody else {
            throw BridgeError.limit("The device's response is larger than 5 MB.")
        }
        let http = response as? HTTPURLResponse
        return LocalFetchRequest.responsePayload(status: http?.statusCode ?? 0, headers: http?.allHeaderFields ?? [:],
                                                 body: data, url: response.url)
    }
}

final class LocalRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        LocalFetchRequest.allowsRedirect(to: request.url) ? request : nil
    }
}
