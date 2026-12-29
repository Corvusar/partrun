import CoreLocation
import SwiftUI
import UserNotifications

/// Asks iOS to show one notification on arrival near a saved shop. iOS watches the place; the app is not woken.
@MainActor
final class ReminderCenter: NSObject, UNUserNotificationCenterDelegate, CLLocationManagerDelegate {
    static let identifier = "partrun.nearby"

    /// Called when the engineer taps the notification, with the shop it was for.
    var open: ((UUID) -> Void)?
    private let location = CLLocationManager()
    private var waiting: CheckedContinuation<CLAuthorizationStatus, Never>?

    override init() {
        super.init()
        location.delegate = self
        UNUserNotificationCenter.current().delegate = self
    }

    var locationAllowed: Bool {
        [.authorizedWhenInUse, .authorizedAlways].contains(location.authorizationStatus)
    }

    /// Notifications first, then location while in use. Returns why it can't remind, or nil.
    func requestPermissions() async -> LocalizedStringResource? {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var notifications = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        if settings.authorizationStatus == .notDetermined {
            notifications = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
        guard notifications else { return "reminder.notificationsOff" }
        var status = location.authorizationStatus
        if status == .notDetermined {
            status = await withCheckedContinuation { continuation in
                waiting = continuation
                location.requestWhenInUseAuthorization()
            }
        }
        return [.authorizedWhenInUse, .authorizedAlways].contains(status) ? nil : "reminder.locationOff"
    }

    func arm(shop: Shop, radius: Double) async throws {
        guard let latitude = shop.latitude, let longitude = shop.longitude else { return }
        let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                                      radius: radius, identifier: Self.identifier)
        region.notifyOnEntry = true
        region.notifyOnExit = false
        let content = UNMutableNotificationContent()
        // Lock screens are seen by others: no shop or part names.
        content.title = String(localized: "reminder.notification.title")
        content.body = String(localized: "reminder.notification.body")
        content.sound = .default
        content.userInfo = ["shopID": shop.id.uuidString]
        let request = UNNotificationRequest(identifier: Self.identifier, content: content,
                                            trigger: UNLocationNotificationTrigger(region: region, repeats: false))
        try await UNUserNotificationCenter.current().add(request)
    }

    func disarm() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.identifier])
    }

    func isArmed() async -> Bool {
        await UNUserNotificationCenter.current().pendingNotificationRequests().contains { $0.identifier == Self.identifier }
    }

    /// When iOS last showed the reminder, if it is still in Notification Center.
    func delivered() async -> Date? {
        await UNUserNotificationCenter.current().deliveredNotifications()
            .first { $0.request.identifier == Self.identifier }?.date
    }

    // The completion-handler forms, because UIKit asserts when the async forms finish off the main thread.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let shop = (response.notification.request.content.userInfo["shopID"] as? String).flatMap(UUID.init(uuidString:))
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let shop { self.open?(shop) }
            }
            done()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        guard status != .notDetermined else { return }
        MainActor.assumeIsolated {
            waiting?.resume(returning: status)
            waiting = nil
        }
    }
}

extension AppModel {
    var reminderShop: Shop? { reminder.flatMap { reminder in shops.first { $0.id == reminder.shopID } } }

    /// Saves the choice, asks for permission if needed, and lets iOS watch. Returns why it couldn't.
    func remind(near shop: Shop, reach: NearbyReminder.Reach) async -> LocalizedStringResource? {
        guard let session, let reminders else { return "error.session" }
        guard shop.hasLocation else { return "reminder.noLocation" }
        if let problem = await reminders.requestPermissions() { return problem }
        reminders.disarm()
        var next = state
        next.reminder = NearbyReminder(shopID: shop.id, reach: reach)
        do { try replace(next, for: session) } catch { return "error.storage" }
        await updateReminder()
        return nil
    }

    func stopReminder() {
        guard let session else { return }
        reminders?.disarm()
        var next = state
        next.reminder = nil
        try? replace(next, for: session)
    }

    /// Notices a reminder iOS has shown, then arms again when there is something to buy and the cooldown is over.
    func updateReminder() async {
        guard !reminderUpdating else {
            reminderUpdateAgain = true
            return
        }
        reminderUpdating = true
        defer { reminderUpdating = false }
        repeat {
            reminderUpdateAgain = false
            await updateReminderOnce()
        } while reminderUpdateAgain
    }

    private func updateReminderOnce() async {
        guard let session, let reminders, var reminder = state.reminder else { return }
        let started = reminder
        let shop = shops.first { $0.id == reminder.shopID }
        guard shop != nil || state.workspace.shops == nil else {
            // The shop was deleted.
            stopReminder()
            return
        }
        let armed = await reminders.isArmed()
        if !armed, reminder.armedAt != nil {
            // iOS removes the request once it fires.
            reminder.firedAt = await reminders.delivered() ?? .now
            reminder.armedAt = nil
        }
        let wanted = reminder.shouldArm(shop: shop, outstanding: itinerary.outstanding(at: reminder.shopID, parts: parts),
                                        now: .now) && reminders.locationAllowed
        if armed, !wanted {
            reminders.disarm()
            reminder.armedAt = nil
        } else if wanted, !armed || reminder.armedAt == nil, let shop {
            // Re-adding under the same identifier replaces a request iOS hasn't dropped yet.
            do {
                try await reminders.arm(shop: shop, radius: reminder.radius)
                reminder.armedAt = .now
            } catch {
                reminder.armedAt = nil
            }
        }
        // Turned off, moved to another shop or signed out meanwhile: iOS must not keep watching for the old one.
        guard self.session?.cacheKey == session.cacheKey, state.reminder == started else {
            reminders.disarm()
            reminderUpdateAgain = true
            return
        }
        guard reminder != started else { return }
        var next = state
        next.reminder = reminder
        try? replace(next, for: session)
    }
}

/// Explains what the reminder uses before iOS asks, then turns it on.
struct ReminderSheet: View {
    let model: AppModel
    let shop: Shop
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var reach = NearbyReminder.Reach.shop
    @State private var failure: LocalizedStringResource?
    @State private var working = false

    var body: some View {
        let replacing = model.reminderShop.flatMap { $0.id == shop.id ? nil : $0 }
        NavigationStack {
            Form {
                Section {
                    Label {
                        Text("reminder.explain \(shop.name)")
                    } icon: {
                        Image(systemName: "location.circle").foregroundStyle(Palette.action)
                    }
                    Text("reminder.privacy").font(.subheadline).foregroundStyle(Palette.secondary)
                }
                .listRowBackground(Palette.surface)
                Section(titled: "reminder.reach") {
                    Picker("reminder.reach", selection: $reach) {
                        Text("reminder.reach.shop").tag(NearbyReminder.Reach.shop)
                        Text("reminder.reach.district").tag(NearbyReminder.Reach.district)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .listRowBackground(Palette.surface)
                Section {
                    if let replacing { Text("reminder.replaces \(replacing.name)").foregroundStyle(Palette.secondary) }
                    if !shop.hasLocation { ErrorLabel(message: "reminder.noLocation") }
                    if let failure {
                        ErrorLabel(message: failure)
                        Button("reminder.openSettings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                } footer: {
                    SectionText("reminder.footer")
                }
                .listRowBackground(Palette.surface)
            }
            .screenBackground()
            .navigationTitle("reminder.title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("common.cancel") { dismiss() } }
            }
            .bottomActions {
                Button("reminder.turnOn") {
                    working = true
                    Task {
                        failure = await model.remind(near: shop, reach: reach)
                        working = false
                        if failure == nil { dismiss() }
                    }
                }
                .buttonStyle(.primary)
                .disabled(working || !shop.hasLocation)
            }
            .onAppear { if let current = model.reminder, current.shopID == shop.id { reach = current.reach } }
        }
    }
}

/// The off switch, and where the reminder points.
struct ReminderSection: View {
    let model: AppModel

    var body: some View {
        Section {
            if let reminder = model.reminder, let shop = model.reminderShop {
                Toggle(isOn: Binding(get: { true }, set: { if !$0 { model.stopReminder() } })) {
                    VStack(alignment: .leading, spacing: Space.tight) {
                        Text(shop.name).foregroundStyle(Palette.text)
                        Text(reminder.reach == .shop ? LocalizedStringKey("reminder.reach.shop") : "reminder.reach.district")
                            .font(.footnote).foregroundStyle(Palette.secondary)
                        if let fired = reminder.firedAt, Date.now.timeIntervalSince(fired) < NearbyReminder.cooldown {
                            Text("reminder.resting \(fired.addingTimeInterval(NearbyReminder.cooldown).formatted(date: .omitted, time: .shortened))")
                                .font(.footnote).foregroundStyle(Palette.secondary)
                        }
                    }
                }
            } else {
                Text("reminder.none").foregroundStyle(Palette.secondary)
            }
        } header: {
            SectionText("reminder.title")
        } footer: {
            SectionText("reminder.settingsFooter")
        }
        .listRowBackground(Palette.surface)
    }
}
