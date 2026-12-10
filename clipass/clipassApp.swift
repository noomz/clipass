import SwiftUI
import SwiftData
import Observation
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let toggleClipboard = Self("toggleClipboard", default: .init(.v, modifiers: [.command, .shift]))
    static let toggleOverlay = Self("toggleOverlay")  // No default — user configures in Settings
}

// Singleton to hold services and ensure single initialization
@MainActor
@Observable
final class AppServices {
    static let shared = AppServices()

    var modelContainer: ModelContainer
    /// Bumped when the store connection is replaced so SwiftUI rebuilds queries against the new context.
    var storeGeneration = 0
    let clipboardMonitor = ClipboardMonitor()
    let transformEngine = TransformEngine()
    let hookEngine = HookEngine()
    let themeManager = ThemeManager()
    let popupSession = BrowserSession()
    let overlaySession = BrowserSession()

    private var isInitialized = false

    private static func openContainer() throws -> ModelContainer {
        try ModelContainer(for: ClipboardItem.self, TransformRule.self, Hook.self, IgnoredApp.self, IgnoredPattern.self, RedactionPattern.self, ContextAction.self, Tag.self)
    }

    private init() {
        do {
            modelContainer = try Self.openContainer()
        } catch {
            // Migration failed — delete corrupt store and retry
            let storeURL = URL.applicationSupportDirectory.appending(path: "default.store")
            for suffix in ["", "-wal", "-shm"] {
                let url = storeURL.deletingLastPathComponent().appending(path: "default.store\(suffix)")
                try? FileManager.default.removeItem(at: url)
            }
            do {
                modelContainer = try Self.openContainer()
            } catch {
                fatalError("Failed to create ModelContainer even after resetting store: \(error)")
            }
        }

        // Initialize after a brief delay to ensure main context is ready
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
            self.initialize()
        }
    }

    func initialize() {
        guard !isInitialized else { return }
        isInitialized = true

        let context = modelContainer.mainContext

        clipboardMonitor.setModelContext(context)
        transformEngine.setModelContext(context)
        hookEngine.setModelContext(context)
        clipboardMonitor.setTransformEngine(transformEngine)
        clipboardMonitor.setHookEngine(hookEngine)
        clipboardMonitor.replaceStore = { AppServices.shared.replaceBrokenStore() }

        TransformEngine.createDefaultRulesIfNeeded(context: context)
        DisplayFormatter.createDefaultPatternsIfNeeded(context: context)

        clipboardMonitor.start()
        startAutoCleanupTimer()

        KeyboardShortcuts.onKeyUp(for: .toggleClipboard) {
            // NSApp.activate() does not open MenuBarExtra in an LSUIElement app.
            ClipboardPopupToggle.toggle()
        }

        KeyboardShortcuts.onKeyUp(for: .toggleOverlay) {
            // DO NOT call NSApp.activate() — overlay is non-activating by design
            OverlayWindowController.shared.toggle()
        }

        // Force-initialize the singleton at launch so the panel is ready before first use.
        _ = OverlayWindowController.shared

        // Start Sparkle at launch so scheduled update checks run without opening Settings.
        _ = UpdateSettings.shared
    }

    /// Opens a new connection to the same store. A restart is what recovers a connection that can no longer see its tables.
    func replaceBrokenStore() -> ModelContext? {
        let source = modelContainer.mainContext
        guard let container = try? Self.openContainer(),
              let context = UnsavedEdits.reopen(source: source, opening: { container.mainContext }) else { return nil }
        if popupSession.isVisible { popupSession.noteRebind() }
        if OverlayWindowController.shared.isPanelVisible { overlaySession.noteRebind() }
        modelContainer = container
        storeGeneration += 1
        transformEngine.setModelContext(context)
        hookEngine.setModelContext(context)
        OverlayWindowController.shared.bindStore()
        return context
    }

    private func startAutoCleanupTimer() {
        performAutoCleanup()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.performAutoCleanup()
            }
        }
    }

    private func performAutoCleanup() {
        let days = UserDefaults.standard.integer(forKey: "autoCleanupDays")
        guard days > 0 else { return }

        guard let cutoffDate = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return }
        let context = modelContainer.mainContext
        let predicate = #Predicate<ClipboardItem> { $0.timestamp < cutoffDate && !$0.isPinned }
        let descriptor = FetchDescriptor<ClipboardItem>(predicate: predicate)

        guard let oldItems = try? context.fetch(descriptor) else { return }
        for item in oldItems {
            context.delete(item)
        }
        if !oldItems.isEmpty {
            try? context.save()
        }
    }
}

@main
struct clipassApp: App {
    @State private var services = AppServices.shared

    init() {
        // Prevent macOS from automatically terminating the app
        // when there are no visible windows (menu bar apps have none).
        // Matches the pattern from exmen to survive sleep/wake cycles.
        ProcessInfo.processInfo.disableAutomaticTermination("Menu bar app must remain running")
        ProcessInfo.processInfo.disableSuddenTermination()
    }

    private static let menuBarIcon: NSImage = {
        guard let icon = Bundle.module.image(forResource: "MenuBarIcon") else {
            preconditionFailure("MenuBarIcon.pdf is missing from the clipass resource bundle.")
        }
        icon.isTemplate = true
        return icon
    }()

    var body: some Scene {
        MenuBarExtra {
            ClipboardPopup(monitor: services.clipboardMonitor, session: services.popupSession)
                .id(services.storeGeneration)
                .modelContext(services.modelContainer.mainContext)
        } label: {
            Image(nsImage: Self.menuBarIcon)
                .accessibilityLabel("clipass")
        }
        .menuBarExtraStyle(.window)

        Window("Settings", id: "settings") {
            SettingsView()
                .id(services.storeGeneration)
                .modelContext(services.modelContainer.mainContext)
                .environment(services.themeManager)
        }
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified)
    }
}
