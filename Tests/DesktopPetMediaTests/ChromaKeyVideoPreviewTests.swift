import AppKit
import AVFoundation
import XCTest
@testable import DesktopPet

final class ChromaKeyVideoPreviewTests: XCTestCase {
    func testWholeClipPreviewPreservesFrameCountAndTransparency() async throws {
        guard let ffmpeg = FFmpegLocator.resolve() else { throw XCTSkip("整段预览测试需要 ffmpeg") }
        try await Task.detached {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let source = try Self.makeSource(in: directory, ffmpeg: ffmpeg)

            let output = directory.appendingPathComponent("preview", isDirectory: true)
            let preview = try ChromaKeyProcessor.shared.renderPreviewMovie(
                localSourceURL: source, settings: .default, outputDirectory: output
            )
            let video = try AlphaVideoEncoder.validate(url: preview.url, expectedFrameCount: 8, fps: 8)
            XCTAssertEqual(video.duration, 1, accuracy: 0.001)
            XCTAssertEqual(preview.duration, video.duration, accuracy: 0.001)
            XCTAssertTrue(video.hasTransparentPixels)
            XCTAssertEqual(Set(video.sampledAlphaRanges.keys), [0, 4, 7])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), ["preview.mov"])
        }.value
    }

    @MainActor
    func testImportSheetPlaysAndSeeksTheWholeClip() async throws {
        guard let ffmpeg = FFmpegLocator.resolve() else { throw XCTSkip("整段预览测试需要 ffmpeg") }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try Self.makeSource(in: directory, ffmpeg: ffmpeg)
        let staging = ImportStaging(
            clipID: UUID().uuidString, displayName: "测试素材", localSourceURL: source,
            clipDirectory: directory, duration: 1
        )
        let controller = ChromaKeyPreviewController(staging: staging)
        let sheet = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(sheet.contentView)
        let controls = Self.descendants(of: content)
        let mode = try XCTUnwrap(controls.compactMap { $0 as? NSSegmentedControl }.first {
            $0.label(forSegment: 1) == "整段预览"
        })
        let progress = try XCTUnwrap(controls.compactMap { $0 as? NSSlider }.first {
            $0.accessibilityLabel() == "预览播放进度"
        })
        let cancel = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == "取消" })
        let layer = try XCTUnwrap(controls.lazy.compactMap { view in
            view.layer?.sublayers?.compactMap { $0 as? AVPlayerLayer }.first
        }.first)
        let parent = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 640),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        parent.orderFront(nil)
        defer { parent.orderOut(nil) }
        let result = Task { await controller.runModal(for: parent) }
        defer {
            if sheet.sheetParent != nil { cancel.performClick(nil) }
        }
        for _ in 0..<100 where sheet.sheetParent == nil {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(sheet.sheetParent === parent)
        XCTAssertEqual(mode.selectedSegment, 0)
        mode.selectedSegment = 1
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(mode.action), to: mode.target, from: mode))

        for _ in 0..<300 where !layer.isReadyForDisplay || (layer.player?.currentTime().seconds ?? 0) < 0.1 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let player = try XCTUnwrap(layer.player)
        XCTAssertTrue(layer.isReadyForDisplay)
        XCTAssertGreaterThan(layer.frame.width, 0)
        XCTAssertTrue(progress.isEnabled)
        XCTAssertGreaterThanOrEqual(player.currentTime().seconds, 0.1)
        let preview = try XCTUnwrap(player.currentItem?.asset as? AVURLAsset)
        XCTAssertTrue(FileManager.default.fileExists(atPath: preview.url.path))

        progress.doubleValue = 0.5
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(progress.action), to: progress.target, from: progress))
        for _ in 0..<100 where abs(player.currentTime().seconds - 0.5) > 0.02 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(player.currentTime().seconds, 0.5, accuracy: 0.02)
        XCTAssertEqual(player.rate, 0)

        let play = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.title == "播放" })
        play.performClick(nil)
        for _ in 0..<100 where play.title != "重播" {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(play.title, "重播")
        XCTAssertEqual(player.currentTime().seconds, 1, accuracy: 0.02)

        cancel.performClick(nil)
        let imported = await result.value
        XCTAssertNil(imported)
        XCTAssertNil(layer.player)
        XCTAssertFalse(FileManager.default.fileExists(atPath: preview.url.path))
    }

    private static func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    private static func makeSource(in directory: URL, ffmpeg: String) throws -> URL {
        let source = directory.appendingPathComponent("source.mp4")
        let generator = Process()
        generator.executableURL = URL(fileURLWithPath: ffmpeg)
        generator.arguments = [
            "-loglevel", "error", "-f", "lavfi",
            "-i", "color=0x00c107:s=96x64:r=8:d=1",
            "-vf", "drawbox=x=24:y=16:w=48:h=32:color=white:t=5",
            "-c:v", "libx264", source.path
        ]
        try generator.run()
        generator.waitUntilExit()
        XCTAssertEqual(generator.terminationStatus, 0)
        return source
    }
}
