import SwiftUI
import UIKit

/// App settings: storage (on device / iCloud Drive), Advanced Settings (zoom, external links),
/// editor, defaults for new documents, notifications and privacy.
struct SettingsScreen: View {
    @EnvironmentObject private var library: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @State private var pendingLocation: StorageLocation?
    @State private var pendingReminders = 0

    var body: some View {
        NavigationStack {
            Form {
                storageSection
                advancedSection
                editorSection
                defaultsSection
                notificationsSection
                privacySection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { pendingReminders = await ReminderCenter.shared.allPendingCount() }
            .confirmationDialog("Move your documents?", isPresented: Binding(get: { pendingLocation != nil }, set: { if !$0 { pendingLocation = nil } }),
                                titleVisibility: .visible, presenting: pendingLocation) { location in
                Button("Move documents to \(location.title)") { Task { await library.changeStorage(to: location, moveDocuments: true) } }
                Button("Switch without moving") { Task { await library.changeStorage(to: location, moveDocuments: false) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Moving copies every document, then removes it from the old place once all copies succeed.")
            }
        }
    }

    private var storageSection: some View {
        Section {
            Picker("Keep documents", selection: Binding(get: { library.activeLocation }, set: { new in
                if new != library.activeLocation { pendingLocation = new }
            })) {
                ForEach(StorageLocation.allCases) { Text($0.title).tag($0) }
            }
            .disabled(library.isBusy)
            if !library.iCloudAvailable {
                Label("iCloud Drive is not available. Sign in to iCloud and allow iCloud Drive for this app.", systemImage: "icloud.slash")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("iCloud Drive") } footer: {
            Text("In iCloud Drive, your HTML files sync to all your devices and appear in the Files app under Glass HTML Studio. Folders or HTML files you add there show up in the library automatically.")
        }
    }

    private var advancedSection: some View {
        Section {
            VStack(alignment: .leading) {
                HStack {
                    Text("Page zoom")
                    Spacer()
                    Text(library.settings.pageZoom.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: $library.settings.pageZoom, in: AppSettings.zoomRange, step: 0.05) {
                    Text("Page zoom")
                } minimumValueLabel: { Image(systemName: "textformat.size.smaller") } maximumValueLabel: { Image(systemName: "textformat.size.larger") }
            }
            if library.settings.pageZoom != 1 { Button("Reset zoom to 100%") { library.settings.pageZoom = 1 } }
            Toggle("Always allow pinch to zoom", isOn: $library.settings.alwaysAllowPinchZoom)
            Picker("External links", selection: $library.settings.externalLinks) {
                ForEach(ExternalLinkBehavior.allCases) { Text($0.title).tag($0) }
            }
        } header: { Text("Advanced Settings") } footer: {
            Text("External links are links to websites, email or phone numbers. Websites always open outside the app; only pages of devices on your local network can open in the preview, when the document allows local devices.")
        }
    }

    private var editorSection: some View {
        Section("Source Code View") {
            Toggle("Syntax highlighting", isOn: $library.settings.syntaxHighlighting)
            Stepper(value: $library.settings.editorFontSize, in: 9...28, step: 1) {
                Text("Font size \(Int(library.settings.editorFontSize)) pt")
            }
            Toggle("Search in HTML includes CSS & JS", isOn: $library.settings.searchIncludesCSSAndJS)
        }
    }

    private var defaultsSection: some View {
        Section {
            Toggle("Allow JavaScript", isOn: $library.settings.defaultPermissions.allowJavaScript)
            Picker("Network", selection: $library.settings.defaultPermissions.network) {
                ForEach(NetworkAccess.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Allow reminders", isOn: $library.settings.defaultPermissions.allowNotifications)
                .disabled(!library.settings.defaultPermissions.allowJavaScript)
        } header: { Text("New documents") } footer: {
            Text("Permissions given to documents you add from now on. Each document can be changed in its own settings. The safest choice is everything off.")
        }
    }

    private var notificationsSection: some View {
        Section {
            LabeledContent("Scheduled reminders", value: "\(pendingReminders)")
            if pendingReminders > 0 {
                Button("Cancel all reminders", role: .destructive) {
                    Task { await ReminderCenter.shared.cancelEverything(); pendingReminders = 0 }
                }
            }
            Button("Notification settings in iOS") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
            }
        } header: { Text("Notifications") } footer: {
            Text("Documents with JavaScript and reminders allowed can schedule notifications with GlassStudio.scheduleReminder(). Tapping one opens the document.")
        }
    }

    private var privacySection: some View {
        Section("Privacy") {
            Label("No accounts, analytics or tracking", systemImage: "hand.raised")
            Label("Previews use a private, non-persistent web view", systemImage: "eye.slash")
            Label("Nothing is uploaded unless you share it", systemImage: "lock.doc")
            Text("WebKit renders documents. It is not a separately audited sandbox: only enable JavaScript or network access for files you trust.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// Opens a published HTTPS page in Safari, Chrome or another browser.
struct ExternalBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var publishedURL = ""
    @State private var notice = ""

    private var validated: URL? { Self.validatedHTTPSURL(publishedURL) }

    /// Accepts only absolute HTTPS URLs with a host and no embedded credentials.
    nonisolated static func validatedHTTPSURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Open in an external browser") {
                    Text("Safari, Chrome and Firefox can't open the app's private files directly. To view a page there, publish it to an HTTPS address first.")
                        .font(.subheadline)
                    TextField("https://your-site.example/index.html", text: $publishedURL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("Open in default browser") { if let url = validated { UIApplication.shared.open(url) } }
                        .disabled(validated == nil)
                    Button("Open in Chrome") {
                        guard let url = validated, let chrome = DocumentScreen.chromeURL(for: url) else { return }
                        if UIApplication.shared.canOpenURL(chrome) { UIApplication.shared.open(chrome) }
                        else { notice = "Chrome isn't installed. Use the default browser or copy the link." }
                    }
                    .disabled(validated == nil)
                    Button("Copy link") {
                        if let url = validated { UIPasteboard.general.string = url.absoluteString; notice = "Link copied. Paste it into Safari, Chrome or Firefox." }
                    }
                    .disabled(validated == nil)
                    if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                }
                Section("Local files") {
                    Text("Use Share in the document menu to send the file or folder, or save it to Files. Publishing is never automatic; don't upload private files to public hosting.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("External browsers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
