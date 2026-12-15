import AppKit
import KeptoraCore
import SwiftUI

@MainActor
private final class KeptoraAppDelegate: NSObject, NSApplicationDelegate {
    let operations = LibraryOperationCoordinator()
    let navigation = MacNavigation()
    let store = StoreEntitlementController()
    lazy var archive = MacArchiveModel(operations: operations)
    private var terminating = false
    private var fallbackWindow: NSWindow?

    func applicationDidFinishLaunching(_ _: Notification) {
        archive.authorizeSuggestions = { [weak self] identifiers in
            guard let self else { return false }
            let ids = identifiers.map { AssetID(rawValue: $0) }
            guard self.store.authorizeReviews(ids) else { return false }
            self.store.recordReviews(ids)
            return true
        }
        // SwiftUI normally creates the main window itself. Only if it hasn't appeared after a generous
        // delay is a fallback window built, so a slow launch doesn't end with two main windows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.focusExistingMainWindow() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                _ = self?.showMainWindowIfNeeded()
            }
        }
        #if DEBUG
        // App Store screenshots: a 1440 × 900 window captures at an accepted 16:10 size.
        if LaunchArguments.contains("-keptoraStoreScreenshotWindow") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Keptora" }) else { return }
                window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1440, height: 900)), display: true)
                window.center()
            }
        }
        #endif
    }

    func applicationShouldHandleReopen(_ _: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        // When the main window was shown (or reopened) here, AppKit must not also open one.
        !showMainWindowIfNeeded()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        operations.beginTermination()
        Task {
            let saved = await archive.prepareForTermination()
            await operations.waitForIdle()
            if !saved { terminating = false; operations.resumeAfterCancelledTermination() }
            sender.reply(toApplicationShouldTerminate: saved)
        }
        return .terminateLater
    }

    /// Brings an existing main window forward. SwiftUI names its scene window after the scene ID until
    /// the root view's marker renames it.
    private func focusExistingMainWindow() -> Bool {
        guard let window = NSApp.windows.first(where: { window in
            window !== fallbackWindow && (window.identifier == MacWindowIdentity.main
                || window.identifier?.rawValue.hasPrefix("main") == true
                || (window.isVisible && window.title == "Keptora"))
        }) else { return false }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// Returns true when a main window is now on screen (an existing one, the SwiftUI scene reopened,
    /// or the fallback), false when another window is visible and nothing was done.
    @discardableResult
    private func showMainWindowIfNeeded() -> Bool {
        if focusExistingMainWindow() { return true }
        // A fallback exists only when SwiftUI never created its window; keep using that one.
        if let fallback = fallbackWindow {
            fallback.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        // The SwiftUI window was shown before and has been closed: reopen the scene instead of
        // building a second root view next to it.
        if let open = navigation.openMainWindow {
            open()
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        if NSApp.windows.contains(where: { $0.isVisible && !($0 is NSPanel) }) {
            return false
        }

        let selectedLang = UserDefaults.standard.string(forKey: "Keptora.AppLanguage") ?? AppLanguage.system.rawValue
        let activeLocale = AppLanguage(rawValue: selectedLang)?.locale ?? .current

        let root = MainRootView()
            .environmentObject(navigation)
            .environmentObject(store)
            .environmentObject(archive)
            .environment(\.locale, activeLocale)
            .task { [store] in await store.refresh() }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1240, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Keptora"
        window.identifier = MacWindowIdentity.main
        // The delegate keeps a strong reference; AppKit must not also release the window on close.
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 650)
        window.contentViewController = NSHostingController(rootView: root)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        fallbackWindow = window
        return true
    }
}

@main
@MainActor
struct KeptoraApp: App {
    @NSApplicationDelegateAdaptor(KeptoraAppDelegate.self) private var appDelegate
    @AppStorage("Keptora.AppLanguage") private var selectedLanguage = AppLanguage.system.rawValue

    private var activeLocale: Locale {
        AppLanguage(rawValue: selectedLanguage)?.locale ?? .current
    }

    var body: some Scene {
        Window("Keptora", id: "main") {
            MainRootView()
                .environmentObject(appDelegate.navigation)
                .environmentObject(appDelegate.store)
                .environmentObject(appDelegate.archive)
                .environment(\.locale, activeLocale)
                .task { await appDelegate.store.refresh() }
        }
        .defaultSize(width: 1240, height: 800)
        .windowResizability(.contentMinSize)
        .windowStyle(.titleBar)
        .commands { MacLibraryCommands(archive: appDelegate.archive, navigation: appDelegate.navigation, language: selectedLanguage) }

        Settings {
            MacSettingsView()
                .environmentObject(appDelegate.store)
                .environmentObject(appDelegate.archive)
                .environment(\.locale, activeLocale)
        }
    }
}

@MainActor
private struct MacLibraryCommands: Commands {
    @ObservedObject var archive: MacArchiveModel
    @ObservedObject var navigation: MacNavigation
    /// The in-app language. Menu titles are resolved with `L10n` so they follow a language change made
    /// in Settings; passing it here rebuilds the menus when it changes.
    let language: String
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(L10n.tr("Add Folder…")) { navigation.selectedRoute = .archive; archive.chooseFolder() }
                .keyboardShortcut("o", modifiers: [.command]).disabled(archive.sourceControlsDisabled)
            Button(L10n.tr("Start Scan")) { navigation.selectedRoute = .archive; archive.analyze() }
                .keyboardShortcut("r", modifiers: [.command]).disabled(!archive.canScanSelectedSources)
            Button(L10n.tr("Cancel Scan")) { archive.cancelAnalysis() }
                .keyboardShortcut(".", modifiers: [.command]).disabled(!archive.analyzing && !archive.analysisPaused)
            Divider()
            Button(L10n.tr("Review Selection")) { navigation.reviewSelectionRequest &+= 1 }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(archive.selection.isEmpty || navigation.selectedRoute == .history || archive.busy)
        }
        // Selection has its own history, separate from text editing. Command-Z in the gallery uses it;
        // in a text field Command-Z stays with the text.
        CommandGroup(after: .undoRedo) {
            Button(L10n.tr("Undo Selection")) { archive.undoSelection() }
                .disabled(!archive.canUndoSelection || archive.busy || navigation.selectedRoute == .history)
            Button(L10n.tr("Redo Selection")) { archive.redoSelection() }
                .disabled(!archive.canRedoSelection || archive.busy || navigation.selectedRoute == .history)
        }
    }
}
