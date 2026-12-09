import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Decodes with AVFoundation so the existing HEVC alpha plane survives another key pass.
enum TransparentClipRekeyer {
    static func previewFrames(
        source: URL, clip: PetClip, settings: ChromaKeySettings, directory: URL
    ) async throws -> [URL] {
        let indexes = [0, clip.frameCount / 2, clip.frameCount - 1]
        let frames = try await renderFrames(
            source: source, clip: clip, settings: settings, directory: directory, samples: Set(indexes)
        )
        let ordered = Array(Set(indexes)).sorted()
        let byIndex = Dictionary(uniqueKeysWithValues: zip(ordered, frames))
        return indexes.compactMap { byIndex[$0] }
    }

    static func previewMovie(
        source: URL, clip: PetClip, settings: ChromaKeySettings, directory: URL
    ) async throws -> ChromaKeyProcessor.PreviewMovie {
        let framesDirectory = directory.appendingPathComponent("frames", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: framesDirectory) }
        let frames = try await renderFrames(source: source, clip: clip, settings: settings, directory: framesDirectory)
        let url = directory.appendingPathComponent("preview.mov")
        try AlphaVideoEncoder.encode(frameURLs: frames, fps: clip.fps, outputURL: url)
        return ChromaKeyProcessor.PreviewMovie(
            url: url, duration: clip.duration, frameDuration: 1 / clip.fps,
            width: clip.displayWidth, height: clip.displayHeight
        )
    }

    static func renderFrames(
        source: URL, clip: PetClip, settings: ChromaKeySettings, directory: URL, samples: Set<Int>? = nil
    ) async throws -> [URL] {
        try Task.checkCancellation()
        guard clip.frameCount > 0, clip.fps.isFinite, clip.fps > 0 else {
            throw ChromaKeyError.invalidVideo
        }
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.mediaCharacteristics).contains(.containsAlphaChannel) else {
            throw ChromaKeyError.processFailed("素材缺少 HEVC 透明通道。")
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ChromaKeyError.invalidVideo }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ChromaKeyError.invalidVideo }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var frameURLs: [URL] = []
        var index = 0
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let sample = output.copyNextSampleBuffer() else { return false }
            defer { index += 1 }
            guard samples?.contains(index) != false else { return true }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { throw ChromaKeyError.invalidVideo }
            let url = directory.appendingPathComponent(String(format: "%05d.png", index + 1))
            try writeFrame(buffer, to: url)
            try EdgeConnectedKeyer.keyPNG(at: url, settings: settings, rekeying: true)
            frameURLs.append(url)
            return true
        }) {}
        guard reader.status == .completed, index == clip.frameCount,
              frameURLs.count == (samples?.count ?? clip.frameCount) else {
            throw reader.error ?? ChromaKeyError.processFailed("素材实际帧数与片段记录不一致。")
        }
        return frameURLs
    }

    private static func writeFrame(_ buffer: CVPixelBuffer, to url: URL) throws {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw ChromaKeyError.invalidVideo
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(
                data: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo
              ),
              let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil
              ) else { throw ChromaKeyError.invalidVideo }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw ChromaKeyError.processFailed("无法写入重新抠图的画面。")
        }
    }
}
