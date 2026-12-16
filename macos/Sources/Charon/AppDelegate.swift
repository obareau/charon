import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = menu()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Charon"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(model: model).frame(minWidth: 960, minHeight: 720))
        window.center()
        window.setFrameAutosaveName("principale")
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openFiles() { model.openFiles() }

    private func menu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let holder = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            return holder
        }
        func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
            NSMenuItem(title: title, action: action, keyEquivalent: key)
        }
        let open = item("Ouvrir des .syx…", #selector(openFiles), "o")
        open.target = self
        let main = NSMenu()
        main.addItem(submenu("Charon", [
            item("À propos de Charon", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
            item("Masquer Charon", #selector(NSApplication.hide(_:)), "h"), .separator(),
            item("Quitter Charon", #selector(NSApplication.terminate(_:)), "q")]))
        main.addItem(submenu("Fichier", [open, .separator(), item("Fermer", #selector(NSWindow.performClose(_:)), "w")]))
        main.addItem(submenu("Édition", [
            item("Copier", #selector(NSText.copy(_:)), "c"),
            item("Tout sélectionner", #selector(NSResponder.selectAll(_:)), "a")]))
        let windows = submenu("Fenêtre", [
            item("Placer dans le Dock", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Réduire/agrandir", #selector(NSWindow.performZoom(_:)))])
        main.addItem(windows)
        NSApp.windowsMenu = windows.submenu
        return main
    }

    /// Un .syx ouvert depuis le Finder, ou déposé sur l'icône.
    func application(_ application: NSApplication, open urls: [URL]) { model.add(urls) }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
