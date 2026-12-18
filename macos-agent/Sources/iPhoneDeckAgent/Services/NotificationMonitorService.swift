import AppKit
import ApplicationServices
import Foundation

/// Monitors macOS NotificationCenter banners via event-driven `AXObserver`.
@MainActor
final class NotificationMonitorService {
    private static let maxStoredNotifications = 25
    private static let notificationTTLSeconds: TimeInterval = 4 * 3600

    private struct StoredNotification {
        let payload: MacNotificationPayload
        let receivedAt: Date
    }

    private var healthTimer: Timer?
    private var debounceScanTask: Task<Void, Never>?
    private var axObserver: AXObserver?
    private var observedPID: pid_t?

    private var activeElements: [String: AXUIElement] = [:]
    private var seenFingerprints: [String: String] = [:]
    private var storedNotifications: [StoredNotification] = []
    private var iconCache: [String: String] = [:]

    private let onNewNotification: (MacNotificationPayload) -> Void
    private let onNotificationDismissed: (String) -> Void
    private let onPermissionChanged: (Bool) -> Void

    private(set) var isTrusted: Bool = AXIsProcessTrusted()

    init(
        onNewNotification: @escaping (MacNotificationPayload) -> Void,
        onNotificationDismissed: @escaping (String) -> Void = { _ in },
        onPermissionChanged: @escaping (Bool) -> Void
    ) {
        self.onNewNotification = onNewNotification
        self.onNotificationDismissed = onNotificationDismissed
        self.onPermissionChanged = onPermissionChanged
    }

    func start() {
        refreshPermissionStatus(prompt: false)
        healthCheckAndAttach()

        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.healthCheckAndAttach()
            }
        }
    }

    func stop() {
        healthTimer?.invalidate()
        healthTimer = nil
        debounceScanTask?.cancel()
        debounceScanTask = nil
        tearDownObserver()
    }

    func requestAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt" as CFString: kCFBooleanTrue!] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        updateTrusted(trusted)

        if !trusted,
           let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(settingsURL)
        }
    }

    func currentActiveNotifications() -> [MacNotificationPayload] {
        pruneExpiredNotifications()
        return storedNotifications.reversed().map(\.payload)
    }

    func dismissNotification(id: String) {
        if let element = activeElements[id] {
            attemptAXDismiss(element: element)
        }
        activeElements.removeValue(forKey: id)
        storedNotifications.removeAll { $0.payload.id == id }
        seenFingerprints = seenFingerprints.filter { $0.value != id }
        onNotificationDismissed(id)
    }

    private func healthCheckAndAttach() {
        pruneExpiredNotifications()
        refreshPermissionStatus(prompt: false)
        guard isTrusted else {
            tearDownObserver()
            return
        }

        guard let ncApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first else {
            tearDownObserver()
            return
        }

        if observedPID != ncApp.processIdentifier {
            attachObserver(to: ncApp.processIdentifier)
            scanNotificationCenterWindows(pid: ncApp.processIdentifier)
        }
    }

    private func scheduleDebouncedScan() {
        debounceScanTask?.cancel()
        debounceScanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self, let pid = self.observedPID else { return }
            self.scanNotificationCenterWindows(pid: pid)
        }
    }

    private func refreshPermissionStatus(prompt: Bool) {
        let trusted: Bool
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt" as CFString: kCFBooleanTrue!] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(options)
        } else {
            trusted = AXIsProcessTrusted()
        }
        updateTrusted(trusted)
    }

    private func updateTrusted(_ newValue: Bool) {
        if newValue != isTrusted {
            isTrusted = newValue
            onPermissionChanged(newValue)
        }
    }

    private func attachObserver(to pid: pid_t) {
        tearDownObserver()

        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<NotificationMonitorService>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in
                monitor.scheduleDebouncedScan()
            }
        }

        let err = AXObserverCreate(pid, callback, &observer)
        guard err == .success, let observer else { return }

        let appElement = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        AXObserverAddNotification(observer, appElement, kAXWindowCreatedNotification as CFString, refcon)
        AXObserverAddNotification(observer, appElement, kAXUIElementDestroyedNotification as CFString, refcon)
        AXObserverAddNotification(observer, appElement, kAXLayoutChangedNotification as CFString, refcon)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)

        self.axObserver = observer
        self.observedPID = pid
    }

    private func tearDownObserver() {
        if let observer = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        axObserver = nil
        observedPID = nil
    }

    private func scanNotificationCenterWindows(pid: pid_t) {
        pruneExpiredNotifications()

        let appElement = AXUIElementCreateApplication(pid)
        var windowsValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue)
        guard result == .success, let windows = windowsValue as? [AXUIElement] else {
            return
        }

        var currentlyVisibleFingerprints = Set<String>()

        for window in windows {
            let bannerNodes = findBannerNodes(in: window, depth: 0)
            for node in bannerNodes {
                let texts = collectStaticTexts(in: node, depth: 0)
                guard !texts.isEmpty else { continue }

                let (appName, title, body) = parseBannerTexts(texts, node: node)
                guard !title.isEmpty || !body.isEmpty else { continue }

                let fingerprint = "\(appName)|\(title)|\(body)"
                currentlyVisibleFingerprints.insert(fingerprint)

                if let existingId = seenFingerprints[fingerprint] {
                    activeElements[existingId] = node
                    continue
                }

                let notifId = "notif-\(UUID().uuidString.prefix(12))"
                let (bundleId, iconBase64) = resolveAppMetadata(appName: appName)

                let payload = MacNotificationPayload(
                    id: notifId,
                    appName: appName,
                    bundleId: bundleId,
                    title: title,
                    body: body,
                    appIconBase64: iconBase64
                )

                seenFingerprints[fingerprint] = notifId
                activeElements[notifId] = node
                recordNotification(payload)
                onNewNotification(payload)
            }
        }

        for (fingerprint, id) in seenFingerprints where !currentlyVisibleFingerprints.contains(fingerprint) {
            seenFingerprints.removeValue(forKey: fingerprint)
            activeElements.removeValue(forKey: id)
        }
    }

    private func recordNotification(_ payload: MacNotificationPayload) {
        storedNotifications.removeAll {
            $0.payload.id == payload.id ||
            ($0.payload.appName == payload.appName && $0.payload.title == payload.title && $0.payload.body == payload.body)
        }
        storedNotifications.insert(StoredNotification(payload: payload, receivedAt: Date()), at: 0)
        if storedNotifications.count > Self.maxStoredNotifications {
            let evicted = storedNotifications.suffix(from: Self.maxStoredNotifications)
            for item in evicted {
                activeElements.removeValue(forKey: item.payload.id)
            }
            storedNotifications = Array(storedNotifications.prefix(Self.maxStoredNotifications))
        }
    }

    private func pruneExpiredNotifications() {
        let cutoff = Date().addingTimeInterval(-Self.notificationTTLSeconds)
        storedNotifications.removeAll { entry in
            if entry.receivedAt < cutoff {
                activeElements.removeValue(forKey: entry.payload.id)
                return true
            }
            return false
        }
        if iconCache.count > 48 {
            iconCache.removeAll(keepingCapacity: true)
        }
    }

    private func findBannerNodes(in element: AXUIElement, depth: Int) -> [AXUIElement] {
        guard depth < 8 else { return [] }

        let subrole = copyStringAttribute(element, kAXSubroleAttribute as CFString) ?? ""
        if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
            return [element]
        }

        let role = copyStringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        let roleDesc = (copyStringAttribute(element, kAXRoleDescriptionAttribute as CFString) ?? "").lowercased()
        if role == "AXGroup" && (roleDesc.contains("notification") || roleDesc.contains("notificación")) {
            return [element]
        }

        var found: [AXUIElement] = []
        for child in copyChildren(element) {
            found.append(contentsOf: findBannerNodes(in: child, depth: depth + 1))
        }
        return found
    }

    private func collectStaticTexts(in element: AXUIElement, depth: Int) -> [String] {
        guard depth < 7 else { return [] }
        var texts: [String] = []

        let role = copyStringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        if role == (kAXStaticTextRole as String) {
            if let value = copyStringAttribute(element, kAXValueAttribute as CFString),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                texts.append(value.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if let title = copyStringAttribute(element, kAXTitleAttribute as CFString),
                      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                texts.append(title.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        for child in copyChildren(element) {
            texts.append(contentsOf: collectStaticTexts(in: child, depth: depth + 1))
        }
        return texts
    }

    private func parseBannerTexts(_ texts: [String], node: AXUIElement) -> (appName: String, title: String, body: String) {
        var cleaned: [String] = []
        for item in texts where cleaned.last != item {
            cleaned.append(item)
        }

        let nodeDesc = copyStringAttribute(node, kAXDescriptionAttribute as CFString) ?? ""
        let inferredApp = nodeDesc
            .components(separatedBy: ",")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if cleaned.count >= 3 {
            return (cleaned[0], cleaned[1], cleaned.dropFirst(2).joined(separator: " "))
        } else if cleaned.count == 2 {
            let app = inferredApp.isEmpty ? "macOS" : inferredApp
            return (app, cleaned[0], cleaned[1])
        } else if cleaned.count == 1 {
            let app = inferredApp.isEmpty ? "macOS" : inferredApp
            return (app, cleaned[0], "")
        }
        return ("macOS", "", "")
    }

    private func attemptAXDismiss(element: AXUIElement) {
        var actionsRef: CFArray?
        if AXUIElementCopyActionNames(element, &actionsRef) == .success,
           let actions = actionsRef as? [String],
           let closeAction = actions.first(where: {
               let lower = $0.lowercased()
               return lower.contains("close") || lower.contains("cancel") || lower.contains("clear") || lower.contains("cerrar")
           }) {
            AXUIElementPerformAction(element, closeAction as CFString)
            return
        }

        if let closeButton = findCloseButton(in: element, depth: 0) {
            AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
        }
    }

    private func findCloseButton(in element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 6 else { return nil }
        let role = copyStringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        if role == (kAXButtonRole as String) {
            let title = (copyStringAttribute(element, kAXTitleAttribute as CFString) ?? "").lowercased()
            let desc = (copyStringAttribute(element, kAXDescriptionAttribute as CFString) ?? "").lowercased()
            if title.contains("close") || title.contains("cerrar") || desc.contains("close") || desc.contains("cerrar") || desc.contains("clear") {
                return element
            }
        }
        for child in copyChildren(element) {
            if let found = findCloseButton(in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private func copyChildren(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        guard result == .success, let children = value as? [AXUIElement] else {
            return []
        }
        return children
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        guard result == .success else { return nil }
        return value as? String
    }

    private func resolveAppMetadata(appName: String) -> (bundleId: String, iconBase64: String?) {
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").caseInsensitiveCompare(appName) == .orderedSame
        }) {
            let bundleId = running.bundleIdentifier ?? "com.apple.notificationcenter"
            if let cached = iconCache[appName] {
                return (bundleId, cached)
            }
            if let icon = running.icon, let base64 = IconRenderer.pngBase64(from: icon, size: 64) {
                iconCache[appName] = base64
                return (bundleId, base64)
            }
            return (bundleId, nil)
        }

        let candidatePath = "/Applications/\(appName).app"
        if FileManager.default.fileExists(atPath: candidatePath) {
            let bundleId = Bundle(path: candidatePath)?.bundleIdentifier ?? "app.\(appName.lowercased())"
            let base64 = iconCache[appName] ?? IconRenderer.appIconBase64(forAppPath: candidatePath, size: 64)
            if let base64 {
                iconCache[appName] = base64
            }
            return (bundleId, base64)
        }

        return ("com.apple.macos", nil)
    }
}
