import AppKit
import Combine
import SwiftData
import XCTest
@testable import clipass

private struct ForcedStoreFailure: Error {}

private final class StoreProbe {
    var failures: Int
    var openings = 0
    var bundleID: String?
    var plantedNewerCopy = false

    init(failures: Int = 0, bundleID: String? = nil) {
        self.failures = failures
        self.bundleID = bundleID
    }
}

@MainActor
final class ClipboardMonitorStoreTests: XCTestCase {
    private var previousLimit: Any?

    override func setUp() {
        super.setUp()
        previousLimit = UserDefaults.standard.object(forKey: "maxHistoryItems")
        UserDefaults.standard.set(100, forKey: "maxHistoryItems")
    }

    override func tearDown() {
        if let previousLimit {
            UserDefaults.standard.set(previousLimit, forKey: "maxHistoryItems")
        } else {
            UserDefaults.standard.removeObject(forKey: "maxHistoryItems")
        }
        super.tearDown()
    }

    func testFailedSaveRetriesOntoReplacementStore() throws {
        let pasteboard = namedPasteboard()
        let original = try Self.makeContainer(name: "clipass-test-original")
        let replacement = try Self.makeContainer(name: "clipass-test-replacement")
        let originalContext = original.mainContext
        let replacementContext = replacement.mainContext

        let probe = StoreProbe(failures: 1)
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        monitor.setModelContext(originalContext)
        monitor.beforeSave = {
            if probe.failures > 0 {
                probe.failures -= 1
                throw ForcedStoreFailure()
            }
        }
        monitor.replaceStore = {
            probe.openings += 1
            return replacementContext
        }
        var captures = 0
        let subscription = monitor.captures.sink { captures += 1 }
        defer { subscription.cancel() }
        monitor.start()
        defer { monitor.stop() }

        let first = "clipass-store-retry-\(UUID().uuidString)"
        ClipboardPayload.text(first).write(to: pasteboard)
        pumpUntil { captures >= 1 }

        XCTAssertEqual(captures, 1)
        XCTAssertEqual(probe.openings, 1)
        XCTAssertEqual(try texts(in: replacementContext), [first])
        XCTAssertEqual(try texts(in: originalContext), [])

        let second = "clipass-store-retry-next-\(UUID().uuidString)"
        ClipboardPayload.text(second).write(to: pasteboard)
        pumpUntil { captures >= 2 }

        XCTAssertEqual(captures, 2)
        XCTAssertEqual(probe.openings, 1)
        XCTAssertEqual(try texts(in: replacementContext), [first, second])
        XCTAssertEqual(try texts(in: originalContext), [])
    }

    func testUnsavedIgnoredAppSurvivesFailedSave() throws {
        let pasteboard = namedPasteboard()
        let original = try Self.makeContainer(name: "clipass-test-unsaved-original")
        let replacement = try Self.makeContainer(name: "clipass-test-unsaved-replacement")
        let originalContext = original.mainContext
        originalContext.autosaveEnabled = false
        let replacementContext = replacement.mainContext
        let bundleID = "com.clipass.pending.\(UUID().uuidString)"
        originalContext.insert(IgnoredApp(bundleId: bundleID, name: "Pending"))

        let probe = StoreProbe(failures: 1)
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        monitor.setModelContext(originalContext)
        monitor.beforeSave = {
            if probe.failures > 0 {
                probe.failures -= 1
                throw ForcedStoreFailure()
            }
        }
        monitor.replaceStore = { replacementContext }
        var captures = 0
        let subscription = monitor.captures.sink { captures += 1 }
        defer { subscription.cancel() }
        monitor.start()
        defer { monitor.stop() }

        let token = "clipass-unsaved-\(UUID().uuidString)"
        ClipboardPayload.text(token).write(to: pasteboard)
        pumpUntil { captures >= 1 }

        let apps = try originalContext.fetch(FetchDescriptor<IgnoredApp>())
        XCTAssertEqual(apps.map(\.bundleId), [bundleID])
        XCTAssertTrue(originalContext.hasChanges)
        XCTAssertEqual(try texts(in: originalContext), [])
        XCTAssertEqual(try texts(in: replacementContext), [token])
    }

    func testTransformDoesNotClobberANewerCopy() throws {
        let pasteboard = namedPasteboard()
        let container = try Self.makeContainer(name: "clipass-test-clobber")
        let context = container.mainContext
        let engine = TransformEngine()
        engine.setModelContext(context)
        context.insert(TransformRule(name: "Mark", pattern: "KEEPTHIS", replacement: "KEPTTHIS"))
        try context.save()

        let probe = StoreProbe()
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        monitor.setModelContext(context)
        monitor.setTransformEngine(engine)
        let first = "KEEPTHIS-\(UUID().uuidString)"
        let newer = "NEWER-\(UUID().uuidString)"
        monitor.beforeSave = {
            guard !probe.plantedNewerCopy else { return }
            probe.plantedNewerCopy = true
            ClipboardPayload.text(newer).write(to: pasteboard)
        }
        var captures = 0
        let subscription = monitor.captures.sink { captures += 1 }
        defer { subscription.cancel() }
        monitor.start()
        defer { monitor.stop() }

        ClipboardPayload.text(first).write(to: pasteboard)
        pumpUntil { captures >= 2 }

        XCTAssertEqual(try texts(in: context), ["KEPTTHIS-\(suffix(of: first))", newer])
        XCTAssertEqual(pasteboard.string(forType: .string), newer)
    }

    func testIgnoredAppStillPublishesTheTransform() throws {
        let pasteboard = namedPasteboard()
        let container = try Self.makeContainer(name: "clipass-test-ignored")
        let context = container.mainContext
        let engine = TransformEngine()
        engine.setModelContext(context)
        let bundleID = "com.clipass.ignored.\(UUID().uuidString)"
        context.insert(TransformRule(name: "Clean", pattern: "RAWTOKEN", replacement: "CLEANTKN"))
        context.insert(IgnoredApp(bundleId: bundleID, name: "Ignored"))
        try context.save()

        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        monitor.setModelContext(context)
        monitor.setTransformEngine(engine)
        monitor.frontmostBundleID = { bundleID }
        var captures = 0
        let subscription = monitor.captures.sink { captures += 1 }
        defer { subscription.cancel() }
        monitor.start()
        defer { monitor.stop() }

        let original = "RAWTOKEN-\(UUID().uuidString)"
        let transformed = "CLEANTKN-\(suffix(of: original))"
        ClipboardPayload.text(original).write(to: pasteboard)
        pumpUntil { pasteboard.string(forType: .string) == transformed }

        XCTAssertEqual(pasteboard.string(forType: .string), transformed)
        XCTAssertEqual(captures, 0)
        XCTAssertEqual(try texts(in: context), [])
    }

    func testNilReconnectIsTriedAgain() throws {
        let pasteboard = namedPasteboard()
        let container = try Self.makeContainer(name: "clipass-test-nil-reopen")
        let probe = StoreProbe()
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        monitor.setModelContext(container.mainContext)
        monitor.reopenDelay = 0
        monitor.beforeSave = { throw ForcedStoreFailure() }
        monitor.replaceStore = {
            probe.openings += 1
            return nil
        }
        monitor.start()
        defer { monitor.stop() }

        ClipboardPayload.text("clipass-reopen-\(UUID().uuidString)").write(to: pasteboard)
        pumpUntil { probe.openings >= 2 }

        XCTAssertGreaterThanOrEqual(probe.openings, 2)
    }

    func testSourceAppStaysWithTheFirstPoll() throws {
        let pasteboard = namedPasteboard()
        let container = try Self.makeContainer(name: "clipass-test-source")
        let context = container.mainContext
        let probe = StoreProbe(failures: 1, bundleID: "com.first.app")
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        monitor.setModelContext(context)
        monitor.frontmostBundleID = { probe.bundleID }
        monitor.afterPollSample = { probe.bundleID = "com.second.app" }
        monitor.beforeSave = {
            if probe.failures > 0 {
                probe.failures -= 1
                throw ForcedStoreFailure()
            }
        }
        var captures = 0
        let subscription = monitor.captures.sink { captures += 1 }
        defer { subscription.cancel() }
        monitor.start()
        defer { monitor.stop() }

        let token = "clipass-source-\(UUID().uuidString)"
        ClipboardPayload.text(token).write(to: pasteboard)
        pumpUntil { captures >= 1 }

        let items = try context.fetch(FetchDescriptor<ClipboardItem>(sortBy: [SortDescriptor(\.timestamp)]))
        XCTAssertEqual(items.map(\.content), [token])
        XCTAssertEqual(items.map(\.sourceApp), ["com.first.app"])
    }

    func testPollDuringASaveKeepsTheCopyThatWasReplaced() throws {
        let pasteboard = namedPasteboard()
        let container = try Self.makeContainer(name: "clipass-test-inbox")
        let context = container.mainContext
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        monitor.setModelContext(context)
        let first = "first-\(UUID().uuidString)"
        let middle = "middle-\(UUID().uuidString)"
        let latest = "latest-\(UUID().uuidString)"
        let probe = StoreProbe()
        monitor.beforeSave = {
            guard !probe.plantedNewerCopy else { return }
            probe.plantedNewerCopy = true
            ClipboardPayload.text(middle).write(to: pasteboard)
            monitor.poll()
            ClipboardPayload.text(latest).write(to: pasteboard)
            monitor.poll()
        }
        var captures = 0
        let subscription = monitor.captures.sink { captures += 1 }
        defer { subscription.cancel() }
        monitor.start()
        defer { monitor.stop() }

        ClipboardPayload.text(first).write(to: pasteboard)
        pumpUntil { captures >= 3 }

        XCTAssertEqual(try texts(in: context), [first, middle, latest])
        XCTAssertEqual(pasteboard.string(forType: .string), latest)
    }

    func testCarryMovesUnsavedSettingsOntoTheNewContext() throws {
        let source = try Self.makeContainer(name: "clipass-test-carry-source")
        let destination = try Self.makeContainer(name: "clipass-test-carry-destination")
        let sourceContext = source.mainContext
        let destinationContext = destination.mainContext
        sourceContext.autosaveEnabled = false
        destinationContext.autosaveEnabled = false

        let editedID = UUID()
        sourceContext.insert(IgnoredApp(id: editedID, bundleId: "com.clipass.edited", name: "Old", isEnabled: true))
        destinationContext.insert(IgnoredApp(id: editedID, bundleId: "com.clipass.edited", name: "Old", isEnabled: true))
        let deletedID = UUID()
        sourceContext.insert(IgnoredApp(id: deletedID, bundleId: "com.clipass.deleted", name: "Gone"))
        destinationContext.insert(IgnoredApp(id: deletedID, bundleId: "com.clipass.deleted", name: "Gone"))
        try sourceContext.save()
        try destinationContext.save()

        let edited = try sourceContext.fetch(FetchDescriptor<IgnoredApp>()).first { $0.id == editedID }
        edited?.name = "New"
        edited?.isEnabled = false
        if let doomed = try sourceContext.fetch(FetchDescriptor<IgnoredApp>()).first(where: { $0.id == deletedID }) {
            sourceContext.delete(doomed)
        }
        let insertedID = UUID()
        sourceContext.insert(IgnoredApp(id: insertedID, bundleId: "com.clipass.inserted", name: "Inserted"))

        UnsavedEdits.carry(from: sourceContext, to: destinationContext)

        let apps = try destinationContext.fetch(FetchDescriptor<IgnoredApp>(sortBy: [SortDescriptor(\.bundleId)]))
        XCTAssertEqual(apps.map(\.bundleId), ["com.clipass.edited", "com.clipass.inserted"])
        XCTAssertEqual(apps.first { $0.id == editedID }?.name, "New")
        XCTAssertEqual(apps.first { $0.id == editedID }?.isEnabled, false)
        XCTAssertEqual(apps.first { $0.id == insertedID }?.name, "Inserted")
    }

    func testBrowserSessionKeepsStateAcrossAnEmptyFlash() {
        let pinnedID = UUID()
        let otherID = UUID()
        let pinned = ClipboardBrowserState.Item(
            id: pinnedID, content: "kept pinned", timestamp: Date(), isPinned: true, tagNames: ["work"]
        )
        let other = ClipboardBrowserState.Item(
            id: otherID, content: "other", timestamp: Date().addingTimeInterval(-10), isPinned: false, tagNames: []
        )
        var browsing = ClipboardBrowserState(items: [pinned, other])
        browsing.openTab(.pinned)
        browsing.setQuery("kept")
        browsing.handle(.togglePreview, isActiveInterface: true)

        let session = BrowserSession()
        session.persist(browsing)
        session.scrollAnchor = pinnedID
        session.editorDraft = .init(itemID: pinnedID, text: "half typed")
        session.noteRebind()

        session.persist(ClipboardBrowserState())
        XCTAssertEqual(session.state.tab, .pinned)
        XCTAssertEqual(session.state.query, "kept")
        XCTAssertEqual(session.state.selectedID, pinnedID)
        XCTAssertEqual(session.state.presentation, .preview)
        XCTAssertEqual(session.state.focus, .preview)
        XCTAssertEqual(session.preferredSelection, pinnedID)
        XCTAssertEqual(session.scrollAnchor, pinnedID)
        XCTAssertEqual(session.editorDraft, .init(itemID: pinnedID, text: "half typed"))
        XCTAssertTrue(session.restoreOnNextAppear)
        XCTAssertTrue(session.holdSavedItems)

        var intact = session.state
        session.adopt([], into: &intact)
        XCTAssertEqual(intact.selectedID, pinnedID)
        XCTAssertEqual(intact.presentation, .preview)

        var degraded = session.state
        degraded.replaceItems([])
        XCTAssertNil(degraded.selectedID)
        XCTAssertEqual(degraded.presentation, .list)
        session.adopt([pinned, other], into: &degraded)
        XCTAssertEqual(degraded.tab, .pinned)
        XCTAssertEqual(degraded.query, "kept")
        XCTAssertEqual(degraded.selectedID, pinnedID)
        XCTAssertEqual(degraded.presentation, .preview)
        XCTAssertEqual(degraded.focus, .preview)

        session.consumeRestore()
        XCTAssertFalse(session.restoreOnNextAppear)
        XCTAssertTrue(session.holdSavedItems)
        session.persist(ClipboardBrowserState())
        XCTAssertEqual(session.state.presentation, .preview)
        XCTAssertEqual(session.state.selectedID, pinnedID)

        session.persist(degraded)
        XCTAssertFalse(session.holdSavedItems)
        XCTAssertFalse(session.restoreOnNextAppear)
        XCTAssertEqual(session.state.presentation, .preview)
        XCTAssertEqual(session.state.selectedID, pinnedID)
        XCTAssertEqual(session.scrollAnchor, pinnedID)
    }

    private static func makeContainer(name: String) throws -> ModelContainer {
        try ModelContainer(
            for: ClipboardItem.self, Tag.self, IgnoredApp.self, IgnoredPattern.self, TransformRule.self,
            configurations: ModelConfiguration(name, isStoredInMemoryOnly: true)
        )
    }

    private func namedPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("clipass-tests-\(UUID())"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }

    private func texts(in context: ModelContext) throws -> [String] {
        let items = try context.fetch(FetchDescriptor<ClipboardItem>(
            sortBy: [SortDescriptor(\.timestamp)]
        ))
        return items.map(\.content)
    }

    private func suffix(of token: String) -> String {
        String(token.split(separator: "-", maxSplits: 1).last ?? "")
    }

    private func pumpUntil(timeout: TimeInterval = 5, _ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !done(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }
}
