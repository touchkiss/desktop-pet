import Foundation
import CoreGraphics
import ImageIO
import DesktopPetCore

enum FirstFrameCalibrationAnalyzer {
    struct Alignment: Equatable, Sendable {
        let scale: Double
        let offset: ClipPositionOffset

        init(clip: PetClip) {
            scale = clip.clipScale
            offset = clip.positionOffset
        }

        init(scale: Double, offset: ClipPositionOffset) {
            self.scale = scale
            self.offset = offset
        }
    }

    struct Batch: Sendable {
        var changes: [String: Alignment] = [:]
        var unchanged = 0
        var skipped = 0
    }

    static func matches(_ target: PetClip, reference: PetClip, threshold: Double) -> Bool {
        target.id != reference.id && !target.isCursorInteractionMaterial && !reference.isCursorInteractionMaterial
            && FrameFingerprint.similarity(target.firstFingerprint, reference.firstFingerprint) >= threshold
    }

    enum AnalysisError: LocalizedError {
        case unreadable
        case noSubject

        var errorDescription: String? {
            switch self {
            case .unreadable: return "首帧缺失或无法读取"
            case .noSubject: return "首帧无有效主体或显示尺寸无效"
            }
        }
    }

    static func silhouette(for clip: PetClip) throws -> FirstFrameSilhouette {
        let url = AppPaths.frameURL(clipID: clip.id, index: 1)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 512,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { throw AnalysisError.unreadable }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { throw AnalysisError.unreadable }
        let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
        guard let result = FirstFrameSilhouette(alpha: alpha, width: width, height: height,
                                              displaySize: CGSize(width: clip.displayWidth, height: clip.displayHeight)) else {
            throw AnalysisError.noSubject
        }
        return result
    }

    static func alignment(for target: PetClip, reference: PetClip) throws -> Alignment? {
        let shape = try silhouette(for: reference)
        return try alignment(for: target, reference: reference, shape: shape)
    }

    private static func alignment(for target: PetClip, reference: PetClip, shape: FirstFrameSilhouette) throws -> Alignment? {
        let targetShape = try silhouette(for: target)
        return targetShape.alignment(to: shape, scale: reference.clipScale, offset: reference.positionOffset)
            .map { Alignment(scale: $0.scale, offset: $0.offset) }
    }

    static func analyze(reference: PetClip, clips: [PetClip], threshold: Double) throws -> Batch {
        let shape = try silhouette(for: reference)
        var batch = Batch()
        for clip in clips where clip.id != reference.id {
            guard matches(clip, reference: reference, threshold: threshold),
                  let result = try? alignment(for: clip, reference: reference, shape: shape) else {
                batch.skipped += 1
                continue
            }
            if Alignment(clip: clip) == result {
                batch.unchanged += 1
            } else {
                batch.changes[clip.id] = result
            }
        }
        return batch
    }
}
