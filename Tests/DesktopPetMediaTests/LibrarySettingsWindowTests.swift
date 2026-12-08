import AppKit
import XCTest
@testable import DesktopPet

final class LibrarySettingsWindowTests: XCTestCase {
    @MainActor
    func testToolbarOpensSettingsWithoutResizingLibraryAndPreservesChanges() throws {
        let app = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(libraryURL: directory.appendingPathComponent("library.json"))
        let controller = LibraryWindowController(store: store, engine: PlaylistEngine())
        let window = try XCTUnwrap(controller.window)
        window.center()
        if let screen = window.screen {
            window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: screen.visibleFrame.maxY - 18))
        }
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func descendants(of view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let content = try XCTUnwrap(window.contentView)
        let settings = try XCTUnwrap(descendants(of: content).compactMap { $0 as? NSButton }.first { $0.title == "设置" })
        let table = try XCTUnwrap(descendants(of: content).compactMap { $0 as? NSTableView }.first)
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        content.layoutSubtreeIfNeeded()
        let listFrame = scroll.convert(scroll.bounds, to: content)
        settings.performClick(nil)
        let settingsWindow = try XCTUnwrap(app.windows.first { $0.isVisible && $0.title == "桌面宠物 · 全局设置" })
        defer { settingsWindow.close() }
        XCTAssertTrue(settingsWindow.styleMask.contains(.closable))
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(settingsWindow.isVisible)
        settings.performClick(nil)
        XCTAssertEqual(app.windows.filter { $0.isVisible && $0.title == settingsWindow.title }.count, 1)
        let settingsContent = try XCTUnwrap(settingsWindow.contentView)
        let tabs = try XCTUnwrap(descendants(of: settingsContent).compactMap { $0 as? NSTabView }.first)
        XCTAssertEqual(tabs.tabViewItems.map(\.label), ["播放", "窗口", "互动", "空闲", "启动"])
        XCTAssertEqual(scroll.convert(scroll.bounds, to: content), listFrame)
        XCTAssertFalse(descendants(of: content).contains { ($0 as? NSButton)?.title == "点击穿透" })
        for item in tabs.tabViewItems {
            tabs.selectTabViewItem(item)
            let page = try XCTUnwrap(item.view)
            page.layoutSubtreeIfNeeded()
            for control in descendants(of: page).compactMap({ $0 as? NSControl }) {
                XCTAssertTrue(page.bounds.insetBy(dx: -1, dy: -1).contains(control.convert(control.bounds, to: page)),
                              "\(item.label) 页的控件超出面板")
            }
        }
        tabs.selectTabViewItem(at: 1)
        let windowPage = try XCTUnwrap(tabs.selectedTabViewItem?.view)
        let toggle = try XCTUnwrap(descendants(of: windowPage).compactMap { $0 as? NSButton }.first { $0.title == "点击穿透" })
        let previous = store.state.clickThrough
        toggle.performClick(nil)
        XCTAssertEqual(store.state.clickThrough, !previous)
        settingsWindow.performClose(nil)
        XCTAssertFalse(settingsWindow.isVisible)
        settings.performClick(nil)
        XCTAssertTrue(settingsWindow.isVisible)
        XCTAssertTrue(tabs.selectedTabViewItem?.view === windowPage)
        tabs.selectTabViewItem(at: 2)
        let effects = try XCTUnwrap(descendants(of: settingsContent).compactMap { $0 as? NSButton }.first { $0.title == "选择特效…" })
        effects.performClick(nil)
        let sheet = try XCTUnwrap(settingsWindow.attachedSheet)
        XCTAssertNil(window.attachedSheet)
        settingsWindow.endSheet(sheet, returnCode: .cancel)
    }
}
