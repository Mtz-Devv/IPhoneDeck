import AppKit
import Combine
import SwiftUI

@main
struct iPhoneDeckAgentMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var editorWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    private let coordinator = AgentCoordinator()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        coordinator.start()
        setupStatusBar()
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.stop()
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "rectangle.grid.3x2.fill", accessibilityDescription: "iPhoneDeck")
            button.imagePosition = .imageLeading
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        self.statusItem = item

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(
                coordinator: coordinator,
                onOpenDeckEditor: { [weak self] in
                    self?.popover?.performClose(nil)
                    self?.openDeckEditor()
                },
                onQuit: {
                    NSApp.terminate(nil)
                }
            )
        )
        self.popover = popover

        coordinator.$connectedClients
            .receive(on: DispatchQueue.main)
            .sink { [weak self] clients in
                guard let button = self?.statusItem?.button else { return }
                let symbolName = clients.isEmpty ? "rectangle.grid.3x2" : "rectangle.grid.3x2.fill"
                button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "iPhoneDeck")
                button.toolTip = clients.isEmpty
                    ? "iPhoneDeck · Esperando iPhone"
                    : "iPhoneDeck · Conectado a \(clients.map(\.deviceName).joined(separator: ", "))"
            }
            .store(in: &cancellables)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverWillShow(_ notification: Notification) {
        coordinator.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        coordinator.setPopoverVisible(false)
    }

    private func openDeckEditor() {
        if let existing = editorWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: DeckEditorView(coordinator: coordinator))
        let window = NSWindow(contentViewController: hosting)
        window.title = "iPhoneDeck — Editor de Deck"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 1140, height: 690))
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self

        self.editorWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === editorWindow, coordinator.hasUnsavedEditorChanges else {
            return true
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Tienes cambios sin guardar en el Editor de Deck"
        alert.informativeText = "¿Quieres guardar y sincronizar tus cambios con tu iPhone antes de cerrar?"
        alert.addButton(withTitle: "Guardar y Sincronizar")
        alert.addButton(withTitle: "Descartar cambios")
        alert.addButton(withTitle: "Cancelar")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            coordinator.commitPendingEditorChanges?()
            return true
        case .alertSecondButtonReturn:
            coordinator.discardEditorChanges()
            return true
        default:
            return false
        }
    }
}
