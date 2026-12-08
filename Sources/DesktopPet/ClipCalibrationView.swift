import AppKit
import DesktopPetCore

/// A paused comparison independent of the full-motion preview and desktop playback.
@MainActor
final class ClipCalibrationView: NSStackView {
    var onAlignment: ((String, Double, ClipPositionOffset) -> Void)?
    var onPositionOffsetChanged: ((String, ClipPositionOffset) -> Void)?
    private let canvas = ClipCalibrationCanvas()
    private let sizeEditor = NSStackView()
    private let alignButton = NSButton(title: "一键对齐", target: nil, action: nil)
    private var matchThreshold = 1.0
    private let referenceInfo = NSTextField(labelWithString: "")
    private let frameSlider = NSSlider()
    private let frameLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let positionLabel = NSTextField(labelWithString: "")
    private let opacitySlider = NSSlider(value: 0.3, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let opacityLabel = NSTextField(labelWithString: "30%")
    private let zoomSlider = NSSlider(value: 1, minValue: 0.2, maxValue: 2, target: nil, action: nil)
    private let zoomLabel = NSTextField(labelWithString: "100%")
    private var current: PetClip?
    private var reference: PetClip?
    private var globalScale = 1.0
    private var frameIndex = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        canvas.onOffsetChanged = { [weak self] point in self?.positionEdited(point) }
        orientation = .vertical
        alignment = .leading
        spacing = 8

        let title = NSTextField(labelWithString: "尺寸标定 · 首帧参照")
        title.font = .boldSystemFont(ofSize: 13)
        addArrangedSubview(title)

        referenceInfo.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        referenceInfo.textColor = .secondaryLabelColor
        addArrangedSubview(referenceInfo)
        let visible = NSButton(checkboxWithTitle: "显示参照", target: self, action: #selector(visibilityChanged(_:)))
        visible.state = .on
        let guides = NSButton(checkboxWithTitle: "辅助线", target: self, action: #selector(guidesChanged(_:)))
        guides.state = .on
        let reset = NSButton(title: "重置对齐", target: self, action: #selector(resetAlignment))
        alignButton.target = self
        alignButton.action = #selector(alignFirstFrame)
        alignButton.toolTip = "按参照首帧对齐当前片段首帧的主体大小和位置"
        alignButton.isHidden = true
        addArrangedSubview(row([visible, guides, reset, alignButton]))
        positionLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        positionLabel.textColor = .secondaryLabelColor
        addArrangedSubview(positionLabel)

        opacitySlider.target = self
        opacitySlider.action = #selector(opacityChanged)
        opacitySlider.isContinuous = true
        opacitySlider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        opacitySlider.setAccessibilityLabel("参照不透明度")
        addArrangedSubview(row([NSTextField(labelWithString: "参照不透明度"), opacitySlider, opacityLabel]))

        canvas.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.widthAnchor.constraint(equalTo: widthAnchor),
            canvas.heightAnchor.constraint(equalToConstant: 320)
        ])
        sizeEditor.orientation = .vertical
        sizeEditor.alignment = .leading
        sizeEditor.spacing = 8
        addArrangedSubview(sizeEditor)

        frameSlider.target = self
        frameSlider.action = #selector(frameChanged)
        frameSlider.isContinuous = true
        frameSlider.widthAnchor.constraint(equalToConstant: 215).isActive = true
        frameSlider.setAccessibilityLabel("标定当前帧")
        frameLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        addArrangedSubview(row([NSTextField(labelWithString: "当前帧"), frameSlider, frameLabel]))

        zoomSlider.target = self
        zoomSlider.action = #selector(zoomChanged)
        zoomSlider.isContinuous = true
        zoomSlider.widthAnchor.constraint(equalToConstant: 180).isActive = true
        zoomSlider.setAccessibilityLabel("标定画布缩放")
        addArrangedSubview(row([NSTextField(labelWithString: "画布缩放"), zoomSlider, zoomLabel]))

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .systemOrange
        statusLabel.preferredMaxLayoutWidth = 400
        addArrangedSubview(statusLabel)
        let hint = NSTextField(wrappingLabelWithString: "点击画布后用方向键微调，Shift＋方向键加快移动，也可拖动实色猫。位置和倍率自动保存并用于桌面播放；画布缩放只影响预览。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 400
        addArrangedSubview(hint)
        hint.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var hasKeyboardFocus: Bool { window?.firstResponder === canvas }

    func focusCanvas() { window?.makeFirstResponder(canvas) }

    /// Keep scale controls next to the bottom of the canvas in a short viewport.
    func setSizeEditor(_ editor: NSView) {
        for view in sizeEditor.arrangedSubviews {
            sizeEditor.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        sizeEditor.addArrangedSubview(editor)
    }

    func configure(clip: PetClip, reference: PetClip?, globalScale: Double, threshold: Double) {
        matchThreshold = threshold
        let changedClip = current?.id != clip.id
        let changedGlobal = self.globalScale != globalScale
        current = clip
        self.globalScale = globalScale
        let changedReference = self.reference?.id != reference?.id
        self.reference = reference
        if changedReference || canvas.referenceImage == nil {
            canvas.referenceImage = reference.flatMap { NSImage(contentsOf: AppPaths.frameURL(clipID: $0.id, index: 1)) }
        }
        if changedClip {
            frameIndex = 1
        }
        frameIndex = min(max(1, clip.frameCount), frameIndex)
        frameSlider.minValue = 1
        frameSlider.maxValue = Double(max(1, clip.frameCount))
        frameSlider.isEnabled = clip.frameCount > 1
        loadCurrentFrame()
        updateSizes()
        if changedClip || changedReference || changedGlobal { fitViewport() }
    }

    func setClipScale(_ scale: Double) {
        current?.clipScale = scale
        if reference?.id == current?.id { reference?.clipScale = scale }
        updateSizes()
    }

    /// Clears current material without discarding the reference snapshot.
    func clearCurrent() {
        current = nil
        alignButton.isHidden = true
        canvas.currentImage = nil
        canvas.needsDisplay = true
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 8
        return stack
    }

    private func loadCurrentFrame() {
        guard let current else { return }
        canvas.currentImage = ClipMedia.image(id: current.id, index: frameIndex, fps: current.fps)
        frameSlider.doubleValue = Double(frameIndex)
        frameLabel.stringValue = "\(frameIndex) / \(max(1, current.frameCount)) 帧"
        updateStatus()
    }

    private func updateSizes() {
        if let current, let reference {
            alignButton.isHidden = !FirstFrameCalibrationAnalyzer.matches(current, reference: reference, threshold: matchThreshold)
        } else {
            alignButton.isHidden = true
        }
        canvas.currentSize = current?.effectiveDisplaySize(globalScale: globalScale) ?? .zero
        canvas.referenceSize = reference?.effectiveDisplaySize(globalScale: globalScale) ?? .zero
        canvas.offset = current?.positionOffset.scaled(globalScale: globalScale) ?? .zero
        canvas.referenceOffset = reference?.positionOffset.scaled(globalScale: globalScale) ?? .zero
        canvas.nudgeStep = PetClipPresentationPolicy.effectiveScale(clipScale: 1, globalScale: globalScale)
        let offset = current?.positionOffset ?? .zero
        positionLabel.stringValue = String(format: "偏移 X %+.1f · Y %+.1f（自动保存）", offset.x, offset.y)
        if let reference {
            referenceInfo.stringValue = String(format: "全局参照 %@ · %.2f× · %.0f × %.0f pt", reference.name, reference.clipScale, canvas.referenceSize.width, canvas.referenceSize.height)
        } else {
            referenceInfo.stringValue = "没有可用的猫猫参照"
        }
        updateStatus()
        canvas.needsDisplay = true
    }

    private func updateStatus() {
        var messages: [String] = []
        if canvas.referenceImage == nil { messages.append("参照首帧缺失，请选择其他片段或重新导入。") }
        if canvas.currentImage == nil { messages.append("当前帧缺失，请切换帧或重新导入。") }
        if !PetClipPresentationPolicy.isValidDisplaySize(canvas.currentSize)
            || !PetClipPresentationPolicy.isValidDisplaySize(canvas.referenceSize) {
            messages.append("素材尺寸无效，无法准确标定。")
        }
        statusLabel.stringValue = messages.joined(separator: " ")
        statusLabel.isHidden = messages.isEmpty
    }

    private func fitViewport() {
        canvas.baseScale = ClipCalibrationGeometry.fitScale(current: canvas.currentSize, reference: canvas.referenceSize, canvas: CGSize(width: 400, height: 320))
        zoomSlider.doubleValue = 1
        zoomChanged()
    }

    @objc private func frameChanged() {
        guard let current else { return }
        frameIndex = min(max(1, current.frameCount), max(1, Int(frameSlider.doubleValue.rounded())))
        loadCurrentFrame()
        canvas.needsDisplay = true
    }

    @objc private func opacityChanged() {
        canvas.referenceOpacity = opacitySlider.doubleValue
        opacityLabel.stringValue = "\(Int((opacitySlider.doubleValue * 100).rounded()))%"
        canvas.needsDisplay = true
    }

    @objc private func zoomChanged() {
        canvas.zoom = zoomSlider.doubleValue
        zoomLabel.stringValue = "\(Int((zoomSlider.doubleValue * 100).rounded()))%"
        canvas.needsDisplay = true
    }

    @objc private func visibilityChanged(_ sender: NSButton) {
        canvas.showsReference = sender.state == .on
        canvas.needsDisplay = true
    }

    @objc private func guidesChanged(_ sender: NSButton) {
        canvas.showsGuides = sender.state == .on
        canvas.needsDisplay = true
    }

    @objc private func alignFirstFrame() {
        guard !alignButton.isHidden, let current, let reference else { return }
        do {
            let source = try FirstFrameCalibrationAnalyzer.silhouette(for: reference)
            guard let alignment = try FirstFrameCalibrationAnalyzer.alignment(for: current, reference: reference, shape: source) else {
                statusLabel.stringValue = "对齐所需的倍率或偏移超出范围。"
                statusLabel.isHidden = false
                return
            }
            frameIndex = 1
            loadCurrentFrame()
            onAlignment?(current.id, alignment.scale, alignment.offset)
        } catch {
            statusLabel.stringValue = error.localizedDescription
            statusLabel.isHidden = false
        }
    }

    @objc private func resetAlignment() {
        positionEdited(.zero)
    }

    private func positionEdited(_ point: CGPoint) {
        guard var current else { return }
        let scale = PetClipPresentationPolicy.effectiveScale(clipScale: 1, globalScale: globalScale)
        let offset = ClipPositionOffset(x: point.x / scale, y: point.y / scale)
        current.positionOffset = offset
        self.current = current
        if reference?.id == current.id { reference?.positionOffset = offset }
        updateSizes()
        onPositionOffsetChanged?(current.id, offset)
    }
}

@MainActor
final class ClipCalibrationCanvas: NSView {
    var onOffsetChanged: ((CGPoint) -> Void)?
    var currentImage: NSImage?
    var referenceImage: NSImage?
    var currentSize: CGSize = .zero
    var referenceSize: CGSize = .zero
    var baseScale: CGFloat = 1
    var zoom: CGFloat = 1
    var offset: CGPoint = .zero
    var referenceOffset: CGPoint = .zero
    var nudgeStep: CGFloat = 1
    var referenceOpacity: CGFloat = 0.3
    var showsReference = true
    var showsGuides = true
    private var dragPoint: CGPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityLabel("尺寸标定画布，点击后方向键微调，Shift加速，拖动自动保存")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        let tile: CGFloat = 16
        NSColor.labelColor.withAlphaComponent(0.045).setFill()
        for y in 0..<Int(ceil(bounds.height / tile)) {
            for x in 0..<Int(ceil(bounds.width / tile)) where (x + y) % 2 == 0 {
                NSRect(x: CGFloat(x) * tile, y: CGFloat(y) * tile, width: tile, height: tile).fill()
            }
        }
        NSGraphicsContext.current?.imageInterpolation = .high
        let scale = drawingScale
        let currentOffset = CGPoint(x: offset.x * scale, y: offset.y * scale)
        let currentRect = ClipCalibrationGeometry.imageRect(size: currentSize, canvas: bounds.size, scale: scale, offset: currentOffset)
        currentImage?.draw(in: currentRect, from: .zero, operation: .sourceOver, fraction: 1)
        // Draw the ghost last so it remains visible over opaque current pixels.
        if showsReference {
            let referenceTranslation = CGPoint(x: referenceOffset.x * scale, y: referenceOffset.y * scale)
            let rect = ClipCalibrationGeometry.imageRect(size: referenceSize, canvas: bounds.size, scale: scale, offset: referenceTranslation)
            referenceImage?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: referenceOpacity)
        }
        if showsGuides {
            NSColor.systemTeal.withAlphaComponent(0.8).setStroke()
            let lines = NSBezierPath()
            lines.setLineDash([4, 4], count: 2, phase: 0)
            lines.move(to: NSPoint(x: bounds.midX, y: 0))
            lines.line(to: NSPoint(x: bounds.midX, y: bounds.height))
            lines.move(to: NSPoint(x: 0, y: ClipCalibrationGeometry.baseline))
            lines.line(to: NSPoint(x: bounds.width, y: ClipCalibrationGeometry.baseline))
            lines.stroke()
        }
        let focused = window?.firstResponder === self
        (focused ? NSColor.keyboardFocusIndicatorColor : NSColor.separatorColor).setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
        border.lineWidth = focused ? 2 : 1
        border.stroke()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let step = nudgeStep * (event.modifierFlags.contains(.shift) ? 10 : 1)
        switch event.keyCode {
        case 123: offset.x -= step
        case 124: offset.x += step
        case 125: offset.y -= step
        case 126: offset.y += step
        default: super.keyDown(with: event); return
        }
        needsDisplay = true
        onOffsetChanged?(offset)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let previous = dragPoint else { return }
        let scale = drawingScale
        guard scale.isFinite, scale > 0 else { return }
        offset.x += (point.x - previous.x) / scale
        offset.y += (point.y - previous.y) / scale
        dragPoint = point
        needsDisplay = true
        onOffsetChanged?(offset)
    }

    override func mouseUp(with event: NSEvent) {
        dragPoint = nil
    }

    /// Resizing the library scales both images together without fitting either separately.
    private var drawingScale: CGFloat {
        baseScale * zoom * min(bounds.width / 400, bounds.height / 320)
    }
}
