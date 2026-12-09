import AppKit
import XCTest
import DesktopPetCore
@testable import DesktopPet

final class ClipPositionCalibrationTests: XCTestCase {
    private func clip() -> PetClip {
        PetClip(id: "position-fixture", name: "测试猫", sourcePath: "fixture.mov", frameCount: 1, fps: 24,
                displayWidth: 200, displayHeight: 200, firstFingerprint: [], lastFingerprint: [],
                nextClipIDs: [], createdAt: Date(timeIntervalSince1970: 100))
    }

    func testOldLibraryDefaultsToZeroAndNewOffsetsRoundTrip() throws {
        var value = clip()
        value.positionOffset = ClipPositionOffset(x: -15, y: 9)
        let encoded = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(PetClip.self, from: encoded).positionOffset, value.positionOffset)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "positionOffset")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(PetClip.self, from: legacy).positionOffset, .zero)
    }

    func testPositionSavesReloadsAndLeavesScaleUntouched() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("library.json")
        let store = LibraryStore(libraryURL: url)
        let value = clip()
        XCTAssertNil(store.update { $0.clips = [value] })
        XCTAssertNil(store.setClipPositionOffset(clipID: value.id, offset: ClipPositionOffset(x: 12, y: -8)))
        let loaded = LibraryStore(libraryURL: url)
        XCTAssertEqual(loaded.clip(id: value.id)?.positionOffset, ClipPositionOffset(x: 12, y: -8))
        XCTAssertEqual(loaded.clip(id: value.id)?.clipScale, value.clipScale)
        // Force a save failure without touching the user's library.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertNotNil(loaded.setClipPositionOffset(clipID: value.id, offset: .zero))
        XCTAssertEqual(loaded.clip(id: value.id)?.positionOffset, ClipPositionOffset(x: 12, y: -8))
    }

    @MainActor
    func testAlignButtonUsesFirstFramesAndCurrentTransitionThreshold() throws {
        _ = NSApplication.shared
        var reference = clip()
        reference.firstFingerprint = [1, 0]
        var target = clip()
        target.id = "alignment-target"
        target.firstFingerprint = [0.8, 0.6]
        target.lastFingerprint = reference.firstFingerprint
        let view = ClipCalibrationView()
        func configure(_ current: PetClip, threshold: Double) {
            view.configure(clip: current, reference: reference, globalScale: 1, threshold: threshold)
        }
        configure(target, threshold: 0.75)
        let buttons = view.views.compactMap { $0 as? NSStackView }.flatMap(\.views).compactMap { $0 as? NSButton }
        let button = try XCTUnwrap(buttons.first { $0.title == "一键对齐" })
        XCTAssertFalse(button.isHidden)
        configure(target, threshold: 0.85)
        XCTAssertTrue(button.isHidden)
        configure(reference, threshold: 0.75)
        XCTAssertTrue(button.isHidden)
    }

    @MainActor
    func testImportSavesAlignmentOnlyForSimilarCatClips() async throws {
        guard let ffmpeg = FFmpegLocator.resolve() else { throw XCTSkip("视频导入测试需要 ffmpeg") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let video = directory.appendingPathComponent("subject.mov")
        let generator = Process()
        generator.executableURL = URL(fileURLWithPath: ffmpeg)
        generator.arguments = [
            "-v", "error", "-f", "lavfi", "-i", "color=c=0x00C107:s=128x128:r=24",
            "-vf", "drawbox=x=32:y=25:w=64:h=78:color=white:t=fill",
            "-frames:v", "3", "-c:v", "mpeg4", video.path
        ]
        try generator.run()
        generator.waitUntilExit()
        XCTAssertEqual(generator.terminationStatus, 0)

        let libraryURL = directory.appendingPathComponent("library.json")
        let store = LibraryStore(libraryURL: libraryURL)
        var imports: [ImportStaging] = []
        defer { imports.forEach(store.discardStaging) }
        func importClip(as type: ClipImportMaterialType = .cat, referenceID: String? = nil) async throws -> PetClip {
            let staging = try store.prepareStaging(from: video)
            imports.append(staging)
            let imported = await store.commitImport(
                staging: staging, settings: .default, materialType: type, alignmentReferenceID: referenceID
            )
            return try XCTUnwrap(imported, store.lastError ?? "导入失败")
        }

        let reference = try await importClip()
        XCTAssertEqual(reference.clipScale, 1)
        XCTAssertEqual(reference.positionOffset, .zero)
        let offset = ClipPositionOffset(x: 7, y: -12)
        XCTAssertNil(store.setClipAlignment(clipID: reference.id, scale: 1.2, offset: offset))

        let target = try await importClip()
        XCTAssertEqual(target.clipScale, 1.2, accuracy: 0.0001)
        XCTAssertEqual(target.positionOffset, offset)
        let loaded = LibraryStore(libraryURL: libraryURL)
        XCTAssertEqual(loaded.clip(id: target.id)?.clipScale, target.clipScale)
        XCTAssertEqual(loaded.clip(id: target.id)?.positionOffset, target.positionOffset)

        let prey = try await importClip(as: .cursorPrey)
        XCTAssertEqual(prey.clipScale, 1)
        XCTAssertEqual(prey.positionOffset, .zero)

        XCTAssertNil(store.update { $0.clips[0].firstFingerprint = [] })
        let mismatch = try await importClip()
        XCTAssertEqual(mismatch.clipScale, 1)
        XCTAssertEqual(mismatch.positionOffset, .zero)

        let explicitReference = try await importClip(referenceID: target.id)
        XCTAssertEqual(explicitReference.clipScale, target.clipScale, accuracy: 0.0001)
        XCTAssertEqual(explicitReference.positionOffset, target.positionOffset)
    }

    @MainActor
    func testGlobalBatchAppliesBothValuesAndProtectsLaterEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LibraryStore(libraryURL: directory.appendingPathComponent("library.json"))
        var reference = clip()
        reference.id = UUID().uuidString
        reference.firstFingerprint = [1, 0]
        reference.clipScale = 1.2
        reference.positionOffset = .init(x: 7, y: -12)
        var target = reference
        target.id = UUID().uuidString
        target.clipScale = 0.8
        target.positionOffset = .zero
        let ids = [reference.id, target.id]
        defer { for id in ids { try? FileManager.default.removeItem(at: AppPaths.clipDirectory(id: id)) } }
        let image = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.white.setFill()
            rect.insetBy(dx: 6, dy: 4).fill()
            return true
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(image.tiffRepresentation)))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        for id in ids {
            _ = AppPaths.framesDirectory(id: id)
            try png.write(to: AppPaths.frameURL(clipID: id, index: 1))
        }
        var mismatch = target
        mismatch.id = UUID().uuidString
        mismatch.firstFingerprint = [0, 1]
        var interaction = target
        interaction.id = UUID().uuidString
        interaction.tags = [ClipTag.cursorInteraction]
        XCTAssertNil(store.update { $0.clips = [reference, target, mismatch, interaction] })
        let batch = ClipBatchCalibrationController(store: store)
        var status = ""
        func align() async {
            let done = expectation(description: "批量完成")
            batch.onStatus = { message in
                status = message
                if !batch.busy { done.fulfill() }
            }
            batch.align(reference: reference)
            await fulfillment(of: [done], timeout: 10)
            batch.onStatus = nil
        }
        await align()
        XCTAssertEqual(status, "已对齐 1 · 原已对齐 0 · 跳过 2")
        let loaded = LibraryStore(libraryURL: directory.appendingPathComponent("library.json"))
        XCTAssertEqual(loaded.clip(id: target.id)?.clipScale, reference.clipScale)
        XCTAssertEqual(loaded.clip(id: target.id)?.positionOffset, reference.positionOffset)
        XCTAssertEqual(loaded.clip(id: mismatch.id), mismatch)
        XCTAssertEqual(loaded.clip(id: interaction.id), interaction)
        await align()
        XCTAssertEqual(status, "已对齐 0 · 原已对齐 1 · 跳过 2")
        batch.undo()
        XCTAssertEqual(store.clip(id: target.id), target)
        await align()
        let manual = ClipPositionOffset(x: 2, y: 9)
        XCTAssertNil(store.setClipPositionOffset(clipID: target.id, offset: manual))
        batch.undo()
        XCTAssertEqual(store.clip(id: target.id)?.positionOffset, manual)
    }

    func testClickFocusKeyboardNudgeAndDragShareOffsetCallback() async throws {
        try await MainActor.run {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 320),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = ClipCalibrationCanvas(frame: NSRect(x: 0, y: 0, width: 400, height: 320))
            canvas.zoom = 2
            window.contentView = canvas
            let windowNumber = window.windowNumber
            var saved: CGPoint?
            canvas.onOffsetChanged = { saved = $0 }
            func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            canvas.mouseDown(with: try mouse(.leftMouseDown, CGPoint(x: 100, y: 100)))
            XCTAssertTrue(window.firstResponder === canvas)
            func key(_ code: UInt16, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                              windowNumber: windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
            }
            canvas.keyDown(with: try key(124))
            canvas.keyDown(with: try key(126, flags: .shift))
            XCTAssertEqual(saved, CGPoint(x: 1, y: 10))
            canvas.keyDown(with: try key(123))
            canvas.keyDown(with: try key(125))
            XCTAssertEqual(saved, CGPoint(x: 0, y: 9))
            canvas.mouseDragged(with: try mouse(.leftMouseDragged, CGPoint(x: 120, y: 110)))
            XCTAssertEqual(saved, CGPoint(x: 10, y: 14))
            window.close()
        }
    }
}
