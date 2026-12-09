import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DesktopPet

final class TransparentClipRekeyTests: XCTestCase {
    @MainActor
    func testRekeyReplacesHEVCAndKeepsExistingAlphaAndClipIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("clip", isDirectory: true)
        let clip = try await Self.makeClip(in: original)
        let store = LibraryStore(libraryURL: root.appendingPathComponent("library.json"))
        XCTAssertNil(store.update {
            $0.clips = [clip]
            $0.activeQueue = [clip.id]
            $0.recentPlaybackIDs = [clip.id]
        })
        let originalMovie = original.appendingPathComponent("animation.mov")
        let initialAlpha = try await Self.alphaSamples(in: originalMovie)
        XCTAssertLessThan(initialAlpha[0], 8)
        XCTAssertGreaterThan(initialAlpha[1], 245)
        XCTAssertGreaterThan(initialAlpha[2], 245)

        let cancelled = try store.prepareRekey(clip: clip, directory: original)
        store.discardStaging(cancelled.preview)
        let cancelledAlpha = try await Self.alphaSamples(in: originalMovie)
        XCTAssertEqual(cancelledAlpha, initialAlpha)

        let staging = try store.prepareRekey(clip: clip, directory: original)
        let previews = root.appendingPathComponent("previews", isDirectory: true)
        let sampleURLs = try await TransparentClipRekeyer.previewFrames(
            source: staging.preview.localSourceURL, clip: clip, settings: .default, directory: previews
        )
        XCTAssertEqual(sampleURLs.map(\.lastPathComponent), ["00001.png", "00003.png", "00004.png"])
        let moviePreview = try await TransparentClipRekeyer.previewMovie(
            source: staging.preview.localSourceURL, clip: clip, settings: .default, directory: previews
        )
        let previewAlpha = try await Self.alphaSamples(in: moviePreview.url)

        try await store.commitRekey(staging: staging, settings: .default)

        let saved = try XCTUnwrap(store.clip(id: clip.id))
        XCTAssertEqual(saved.name, clip.name)
        XCTAssertEqual(saved.sourcePath, clip.sourcePath)
        XCTAssertEqual(saved.tags, clip.tags)
        XCTAssertEqual(saved.clipScale, clip.clipScale)
        XCTAssertEqual(saved.positionOffset, clip.positionOffset)
        XCTAssertEqual(saved.frameCount, clip.frameCount)
        XCTAssertEqual(saved.fps, clip.fps)
        XCTAssertEqual(saved.displayWidth, clip.displayWidth)
        XCTAssertEqual(saved.displayHeight, clip.displayHeight)
        XCTAssertEqual(store.state.activeQueue, [clip.id])
        XCTAssertEqual(store.state.recentPlaybackIDs, [clip.id])
        XCTAssertNotEqual(saved.firstFingerprint, clip.firstFingerprint)
        XCTAssertTrue(ClipMediaMigration.isUpToDate(saved, directory: original))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.preview.clipDirectory.path))
        XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("source.mp4")), Data([1, 2, 3]))
        let newAlpha = try await Self.alphaSamples(in: originalMovie)
        XCTAssertEqual(newAlpha, previewAlpha)
        XCTAssertLessThan(newAlpha[0], 8)
        XCTAssertLessThan(newAlpha[1], 8)
        XCTAssertGreaterThan(newAlpha[2], 245)
    }

    @MainActor
    func testFailedLibrarySaveRollsBackRekeyedMedia() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("clip", isDirectory: true)
        let clip = try await Self.makeClip(in: original)
        let libraryURL = root.appendingPathComponent("library.json")
        let store = LibraryStore(libraryURL: libraryURL)
        XCTAssertNil(store.update { $0.clips = [clip] })
        let staging = try store.prepareRekey(clip: clip, directory: original)
        let movie = original.appendingPathComponent("animation.mov")
        let before = try Data(contentsOf: movie)
        try FileManager.default.removeItem(at: libraryURL)
        try FileManager.default.createDirectory(at: libraryURL, withIntermediateDirectories: false)

        do {
            try await store.commitRekey(staging: staging, settings: .default)
            XCTFail("本次保存应失败")
        } catch {
            XCTAssertEqual(try Data(contentsOf: movie), before)
            XCTAssertEqual(store.clip(id: clip.id), clip)
            XCTAssertTrue(ClipMediaMigration.isUpToDate(clip, directory: original))
        }
    }

    private static func makeClip(in directory: URL) async throws -> PetClip {
        try await Task.detached {
            let frames = directory.appendingPathComponent("frames", isDirectory: true)
            try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
            let source = directory.appendingPathComponent("source.mp4")
            try Data([1, 2, 3]).write(to: source)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 48 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(red: 0.8, green: 0.5, blue: 0.4, alpha: 1)
            context.fill(CGRect(x: 8, y: 6, width: 32, height: 20))
            context.setFillColor(red: 0, green: 193.0 / 255, blue: 7.0 / 255, alpha: 1)
            context.fill(CGRect(x: 18, y: 10, width: 12, height: 12))
            let image = try XCTUnwrap(context.makeImage())
            for index in 1...4 {
                let url = frames.appendingPathComponent(String(format: "%05d.png", index))
                let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.png.identifier as CFString, 1, nil
                ))
                CGImageDestinationAddImage(writer, image, nil)
                XCTAssertTrue(CGImageDestinationFinalize(writer))
            }
            let fingerprint = FrameFingerprint.make(from: image)
            var clip = PetClip(
                id: "rekey-fixture", name: "测试猫", sourcePath: source.path,
                frameCount: 4, fps: 8, displayWidth: 48, displayHeight: 32,
                firstFingerprint: fingerprint, lastFingerprint: fingerprint,
                nextClipIDs: [], createdAt: Date()
            )
            clip.tags = [ClipTag.petting]
            clip.clipScale = 0.7
            clip.positionOffset = .init(x: 3, y: -4)
            try ClipMediaMigration.convert(clip, keepBackup: false, directory: directory)
            return clip
        }.value
    }

    private static func alphaSamples(in movie: URL) async throws -> [UInt8] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: .zero).image
        let context = try XCTUnwrap(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return [2, 24, 12].map { pixels[(16 * image.width + $0) * 4 + 3] }
    }
}
