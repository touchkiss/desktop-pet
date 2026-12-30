import AppKit
import DesktopPetCore
import XCTest
@testable import DesktopPet

final class RecentPlaybackTests: XCTestCase {
    @MainActor
    func testPlaybackSaveTimerBatchesChangesAndRetriesFailedWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = root.appendingPathComponent("library.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LibraryStore(libraryURL: file, playbackSaveInterval: 0.2)
        let clip = PetClip(id: "timer", name: "timer", sourcePath: "", frameCount: 1, fps: 24,
                           displayWidth: 80, displayHeight: 60, firstFingerprint: [], lastFingerprint: [],
                           nextClipIDs: [], createdAt: Date())
        XCTAssertNil(store.update { $0.clips = [clip] })
        store.recordPlay(id: clip.id)
        store.recordPlay(id: clip.id)
        try await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(LibraryStore(libraryURL: file).clip(id: clip.id)?.playCount, 0)
        try FileManager.default.removeItem(at: root)
        store.flushPlaybackHistory()
        XCTAssertNotNil(store.lastError)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: file.path) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(LibraryStore(libraryURL: file).clip(id: clip.id)?.playCount, 2)
        store.recordPlay(id: clip.id)
        XCTAssertNil(store.update { $0.activeQueue = [clip.id] })
        XCTAssertEqual(LibraryStore(libraryURL: file).clip(id: clip.id)?.playCount, 3)
        try FileManager.default.removeItem(at: file)
        store.flushPlaybackHistory()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testPlayHistoryKeepsTenUniqueClipsAndPersistsOrder() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LibraryStore(libraryURL: file)
        store.update { state in
            state.clips = (0..<12).map { index in
                PetClip(id: "clip-\(index)", name: "片段 \(index)", sourcePath: "",
                        frameCount: 1, fps: 24, displayWidth: 80, displayHeight: 60,
                        firstFingerprint: [], lastFingerprint: [], nextClipIDs: [], createdAt: Date())
            }
            state.activeQueue = ["clip-0"]
        }
        for index in 0..<12 { store.recordPlay(id: "clip-\(index)") }
        store.recordPlay(id: "clip-6")
        store.recordPlay(id: "missing")

        XCTAssertTrue(LibraryStore(libraryURL: file).state.recentPlaybackIDs.isEmpty)
        store.flushPlaybackHistory()
        let restored = LibraryStore(libraryURL: file)
        XCTAssertEqual(restored.state.recentPlaybackIDs, [
            "clip-6", "clip-11", "clip-10", "clip-9", "clip-8", "clip-7",
            "clip-5", "clip-4", "clip-3", "clip-2"
        ])
        XCTAssertEqual(restored.state.activeQueue, ["clip-0"])
        XCTAssertEqual(restored.clip(id: "clip-6")?.playCount, 2)
    }

    @MainActor
    func testRecentMenuLocatesClipAcrossTabsWithoutChangingPlayback() throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LibraryStore(libraryURL: file)
        let cat = PetClip(id: "recent-test-cat", name: "猫咪素材", sourcePath: "", frameCount: 1, fps: 24,
                          displayWidth: 80, displayHeight: 60, firstFingerprint: [], lastFingerprint: [],
                          nextClipIDs: [], createdAt: Date())
        var target = cat
        target.id = "recent-test-target"
        target.name = "鼠标目标"
        target.tags = [ClipTag.cursorPrey]
        store.update {
            $0.clips = [cat, target]
            $0.activeQueue = [cat.id]
        }
        let engine = PlaylistEngine()
        engine.attach(store: store)
        defer { engine.stop() }
        store.recordPlay(id: target.id)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = LibraryWindowController(store: store, engine: engine, defaults: defaults)
        let content = try XCTUnwrap(controller.window?.contentView)
        let controls = Self.descendants(of: content)
        let recent = try XCTUnwrap(controls.compactMap { $0 as? NSPopUpButton }.first {
            $0.item(at: 0)?.title == "最近播放"
        })
        let menu = try XCTUnwrap(recent.menu)
        controller.menuNeedsUpdate(menu)
        let entry = try XCTUnwrap(menu.item(at: 1))
        XCTAssertEqual(entry.title, "鼠标目标")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(entry.action), to: entry.target, from: entry))

        let tabs = try XCTUnwrap(controls.compactMap { $0 as? NSSegmentedControl }.first {
            $0.selectedSegment == ClipLibraryTab.cursorTargets.rawValue
        })
        XCTAssertEqual(tabs.selectedSegment, ClipLibraryTab.cursorTargets.rawValue)
        XCTAssertEqual(controls.compactMap { $0 as? NSTableView }.first?.selectedRow, 0)
        XCTAssertEqual(engine.currentClipID, cat.id)
        XCTAssertEqual(store.state.activeQueue, [cat.id])
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    @MainActor
    func testDesktopPlaybackChangesLeaveTheDetailPreviewAtItsScrubPosition() async throws {
        _ = NSApplication.shared
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = LibraryStore(libraryURL: file)
        let first = PetClip(
            id: UUID().uuidString, name: "第一段", sourcePath: "", frameCount: 30, fps: 1,
            displayWidth: 80, displayHeight: 60, firstFingerprint: [],
            lastFingerprint: [], nextClipIDs: [], createdAt: Date()
        )
        var second = first
        second.id = UUID().uuidString
        second.name = "第二段"
        store.update { $0.clips = [first, second] }
        let engine = PlaylistEngine()
        engine.attach(store: store)
        defer { engine.stop() }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = LibraryWindowController(store: store, engine: engine, defaults: defaults)
        let window = try XCTUnwrap(library.window)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let content = try XCTUnwrap(window.contentView)
        let table = try XCTUnwrap(Self.descendants(of: content).compactMap { $0 as? NSTableView }.first)
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let preview = try XCTUnwrap(Self.descendants(of: content).compactMap { $0 as? ClipPreviewPlayer }.first)
        let slider = try XCTUnwrap(preview.subviews.compactMap { $0 as? NSSlider }.first)
        slider.doubleValue = 17
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(slider.action), to: slider.target, from: slider))

        engine.playClip(id: first.id)
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertEqual(slider.doubleValue, 17)
    }
}
