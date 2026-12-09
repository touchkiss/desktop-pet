import AppKit
import DesktopPetCore
import XCTest
@testable import DesktopPet

final class RecentPlaybackTests: XCTestCase {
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
}
