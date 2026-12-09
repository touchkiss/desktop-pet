import AppKit
import AVFoundation
import DesktopPetCore

/// Modal sheet for tuning chroma key with sample frames or whole-clip playback.
@MainActor
final class ChromaKeyPreviewController: NSWindowController {
    private let staging: ImportStaging
    private let rekeyClip: PetClip?
    private var settings: ChromaKeySettings
    private var continuation: CheckedContinuation<ChromaKeyPreviewResult?, Never>?

    private let previewStack = NSStackView()
    private let movieSurface = CheckerboardImageView()
    private let movieLayer = AVPlayerLayer()
    private let playbackControls = NSStackView()
    private let playButton = NSButton()
    private let progressSlider = NSSlider()
    private let previewMode = NSSegmentedControl(
        labels: ["抽帧预览", "整段预览"], trackingMode: .selectOne, target: nil, action: nil
    )
    private let similaritySlider = NSSlider()
    private let blendSlider = NSSlider()
    private let despillSlider = NSSlider()
    private let similarityValue = NSTextField(labelWithString: "")
    private let blendValue = NSTextField(labelWithString: "")
    private let despillValue = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "正在生成预览…")
    private let spinner = NSProgressIndicator()
    private let materialTypeControl = NSSegmentedControl(
        labels: ["猫猫", "鼠标互动目标素材"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private var previewTask: Task<Void, Never>?
    private var previewGeneration = 0
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var movieDirectory: URL?
    private var movieDuration: TimeInterval = 0
    private var lastFrameTime: TimeInterval = 0

    init(staging: ImportStaging, initial: ChromaKeySettings = .default, rekeyClip: PetClip? = nil) {
        self.staging = staging
        self.rekeyClip = rekeyClip
        self.settings = initial.clamped()

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 580),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let title = rekeyClip == nil ? "抠绿幕预览" : "重新抠图"
        window.title = "\(title) · \(staging.displayName)"
        super.init(window: window)
        buildUI()
        refreshValueLabels()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Present as a sheet and wait for Accept (settings) or Cancel (nil).
    func runModal(for parent: NSWindow) async -> ChromaKeyPreviewResult? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            parent.beginSheet(window!) { _ in }
            schedulePreview(immediate: true)
        }
    }

    private func finish(_ result: ChromaKeyPreviewResult?) {
        previewTask?.cancel()
        previewTask = nil
        previewGeneration += 1
        clearMovie()
        if let parent = window?.sheetParent {
            parent.endSheet(window!)
        } else {
            window?.close()
        }
        continuation?.resume(returning: result)
        continuation = nil
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 12
        root.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        let hint = NSTextField(wrappingLabelWithString: rekeyClip == nil
            ? "拖动滑块调整抠图效果，切到「整段预览」可播放抠绿后的视频。"
            : "在当前透明视频上清理残留绿幕。已抠除的像素无法恢复，保存后将替换当前片段。")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        hint.preferredMaxLayoutWidth = 720
        root.addArrangedSubview(hint)

        let materialRow = NSStackView()
        materialRow.orientation = .horizontal
        materialRow.spacing = 10
        let materialLabel = NSTextField(labelWithString: "素材类型")
        materialLabel.font = .systemFont(ofSize: 12, weight: .medium)
        materialTypeControl.selectedSegment = ClipImportMaterialType.cat.rawValue
        materialTypeControl.setContentHuggingPriority(.required, for: .horizontal)
        if rekeyClip == nil {
            materialRow.addArrangedSubview(materialLabel)
            materialRow.addArrangedSubview(materialTypeControl)
        }
        materialRow.addArrangedSubview(NSView())
        previewMode.selectedSegment = 0
        previewMode.target = self
        previewMode.action = #selector(previewModeChanged)
        materialRow.addArrangedSubview(previewMode)
        root.addArrangedSubview(materialRow)

        previewStack.orientation = .horizontal
        previewStack.spacing = 12
        previewStack.distribution = .fillEqually
        previewStack.setContentHuggingPriority(.defaultLow, for: .vertical)
        let previewArea = NSView()
        previewArea.heightAnchor.constraint(equalToConstant: 260).isActive = true
        root.addArrangedSubview(previewArea)
        previewArea.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -32).isActive = true

        movieSurface.wantsLayer = true
        movieSurface.layer?.cornerRadius = 8
        movieSurface.layer?.masksToBounds = true
        movieSurface.videoLayer = movieLayer
        movieLayer.videoGravity = .resize
        movieSurface.isHidden = true

        for view in [previewStack, movieSurface] {
            view.translatesAutoresizingMaskIntoConstraints = false
            previewArea.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: previewArea.topAnchor),
                view.bottomAnchor.constraint(equalTo: previewArea.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: previewArea.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: previewArea.trailingAnchor)
            ])
        }

        for _ in 0..<3 {
            previewStack.addArrangedSubview(makePreviewSlot(title: "—"))
        }

        let statusRow = NSStackView()
        statusRow.orientation = .horizontal
        statusRow.spacing = 8
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusRow.addArrangedSubview(spinner)
        statusRow.addArrangedSubview(statusLabel)
        root.addArrangedSubview(statusRow)

        playbackControls.orientation = .horizontal
        playbackControls.spacing = 10
        playbackControls.isHidden = true
        playButton.title = "播放"
        playButton.bezelStyle = .rounded
        playButton.target = self
        playButton.action = #selector(togglePlayback)
        playButton.setContentHuggingPriority(.required, for: .horizontal)
        progressSlider.minValue = 0
        progressSlider.isContinuous = true
        progressSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        progressSlider.target = self
        progressSlider.action = #selector(seekPlayback)
        progressSlider.setAccessibilityLabel("预览播放进度")
        playbackControls.addArrangedSubview(playButton)
        playbackControls.addArrangedSubview(progressSlider)
        statusRow.addArrangedSubview(playbackControls)

        root.addArrangedSubview(makeSliderRow(
            title: "抠图强度",
            detail: "调节外围抠图范围。被主体围住的绿幕会按颜色自动识别。",
            slider: similaritySlider,
            valueLabel: similarityValue,
            min: 0.04, max: 0.50, value: settings.similarity
        ))
        root.addArrangedSubview(makeSliderRow(
            title: "边缘羽化",
            detail: "柔化主体轮廓和内部抠图边缘。",
            slider: blendSlider,
            valueLabel: blendValue,
            min: 0.0, max: 0.35, value: settings.blend
        ))
        root.addArrangedSubview(makeSliderRow(
            title: "去绿边",
            detail: "只处理轮廓附近的溢色",
            slider: despillSlider,
            valueLabel: despillValue,
            min: 0.0, max: 0.85, value: settings.despillMix
        ))

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 10
        let reset = NSButton(title: "恢复默认", target: self, action: #selector(resetDefaults))
        reset.bezelStyle = .rounded
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelImport))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        let accept = NSButton(
            title: rekeyClip == nil ? "接受并导入" : "保存并替换",
            target: self, action: #selector(acceptImport)
        )
        accept.bezelStyle = .rounded
        accept.keyEquivalent = "\r"
        buttons.addArrangedSubview(reset)
        buttons.addArrangedSubview(NSView())
        buttons.addArrangedSubview(cancel)
        buttons.addArrangedSubview(accept)
        root.addArrangedSubview(buttons)
    }

    private func makePreviewSlot(title: String) -> NSView {
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .centerX
        box.spacing = 6

        let checker = CheckerboardImageView()
        checker.translatesAutoresizingMaskIntoConstraints = false
        checker.heightAnchor.constraint(equalToConstant: 220).isActive = true
        checker.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        checker.wantsLayer = true
        checker.layer?.cornerRadius = 8
        checker.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.alignment = .center

        box.addArrangedSubview(checker)
        box.addArrangedSubview(label)
        box.identifier = NSUserInterfaceItemIdentifier(title)
        return box
    }

    private func makeSliderRow(
        title: String,
        detail: String,
        slider: NSSlider,
        valueLabel: NSTextField,
        min: Double,
        max: Double,
        value: Double
    ) -> NSView {
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2

        let head = NSStackView()
        head.orientation = .horizontal
        head.spacing = 8
        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)
        head.addArrangedSubview(titleField)
        head.addArrangedSubview(NSView())
        head.addArrangedSubview(valueLabel)

        let tip = NSTextField(labelWithString: detail)
        tip.font = .systemFont(ofSize: 10)
        tip.textColor = .tertiaryLabelColor

        slider.minValue = min
        slider.maxValue = max
        slider.doubleValue = value
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.isContinuous = true

        col.addArrangedSubview(head)
        col.addArrangedSubview(tip)
        col.addArrangedSubview(slider)
        return col
    }

    private func refreshValueLabels() {
        similarityValue.stringValue = String(format: "%.2f", settings.similarity)
        blendValue.stringValue = String(format: "%.2f", settings.blend)
        despillValue.stringValue = String(format: "%.2f", settings.despillMix)
    }

    private func readSettingsFromSliders() {
        settings.similarity = similaritySlider.doubleValue
        settings.blend = blendSlider.doubleValue
        settings.despillMix = despillSlider.doubleValue
        settings = settings.clamped()
        refreshValueLabels()
    }

    @objc private func sliderChanged() {
        readSettingsFromSliders()
        schedulePreview(immediate: false)
    }

    @objc private func resetDefaults() {
        settings = .default
        similaritySlider.doubleValue = settings.similarity
        blendSlider.doubleValue = settings.blend
        despillSlider.doubleValue = settings.despillMix
        refreshValueLabels()
        schedulePreview(immediate: true)
    }

    @objc private func cancelImport() {
        finish(nil)
    }

    @objc private func acceptImport() {
        readSettingsFromSliders()
        let materialType = ClipImportMaterialType(rawValue: materialTypeControl.selectedSegment) ?? .cat
        finish(ChromaKeyPreviewResult(settings: settings, materialType: materialType))
    }

    @objc private func previewModeChanged() {
        let showsMovie = previewMode.selectedSegment == 1
        previewStack.isHidden = showsMovie
        movieSurface.isHidden = !showsMovie
        playbackControls.isHidden = !showsMovie
        schedulePreview(immediate: true)
    }

    private func schedulePreview(immediate: Bool) {
        previewTask?.cancel()
        previewGeneration += 1
        let generation = previewGeneration
        let settingsSnapshot = settings
        let staging = staging
        let rekeyClip = rekeyClip
        let showsMovie = previewMode.selectedSegment == 1
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-pet-preview-\(UUID().uuidString)", isDirectory: true)

        clearMovie()
        spinner.startAnimation(nil)
        statusLabel.stringValue = showsMovie ? "正在生成整段预览…" : "正在生成抽帧预览…"

        previewTask = Task.detached(priority: .userInitiated) { [weak self] in
            var keepsMovie = false
            defer {
                if !keepsMovie { try? FileManager.default.removeItem(at: directory) }
            }
            do {
                if !immediate { try await Task.sleep(nanoseconds: 350_000_000) }
                try Task.checkCancellation()
                if showsMovie {
                    let movie: ChromaKeyProcessor.PreviewMovie
                    if let rekeyClip {
                        movie = try await TransparentClipRekeyer.previewMovie(
                            source: staging.localSourceURL, clip: rekeyClip,
                            settings: settingsSnapshot, directory: directory
                        )
                    } else {
                        movie = try ChromaKeyProcessor.shared.renderPreviewMovie(
                            localSourceURL: staging.localSourceURL,
                            settings: settingsSnapshot, outputDirectory: directory
                        )
                    }
                    try Task.checkCancellation()
                    keepsMovie = await MainActor.run { [weak self] in
                        guard let self, generation == self.previewGeneration else { return false }
                        self.installMovie(movie, directory: directory)
                        return true
                    }
                } else {
                    let urls: [URL]
                    if let rekeyClip {
                        urls = try await TransparentClipRekeyer.previewFrames(
                            source: staging.localSourceURL, clip: rekeyClip,
                            settings: settingsSnapshot, directory: directory
                        )
                    } else {
                        urls = try ChromaKeyProcessor.shared.renderPreviewFrames(
                            localSourceURL: staging.localSourceURL, settings: settingsSnapshot,
                            outputDirectory: directory, duration: staging.duration
                        )
                    }
                    let images = try urls.map { NSImage(data: try Data(contentsOf: $0)) }
                    try Task.checkCancellation()
                    await MainActor.run { [weak self] in
                        guard let self, generation == self.previewGeneration else { return }
                        self.applyPreviewImages(images)
                        self.spinner.stopAnimation(nil)
                        self.statusLabel.stringValue = "预览已更新 · 前 / 中 / 后三帧"
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, generation == self.previewGeneration else { return }
                    self.spinner.stopAnimation(nil)
                    self.statusLabel.stringValue = "预览失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func installMovie(_ movie: ChromaKeyProcessor.PreviewMovie, directory: URL) {
        let player = AVPlayer(url: movie.url)
        player.isMuted = true
        self.player = player
        movieDirectory = directory
        movieDuration = movie.duration
        lastFrameTime = movie.duration - movie.frameDuration
        movieSurface.videoSize = CGSize(width: movie.width, height: movie.height)
        movieLayer.player = player

        progressSlider.maxValue = movie.duration
        progressSlider.doubleValue = 0
        progressSlider.isEnabled = true
        playButton.isEnabled = true

        let generation = previewGeneration
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 20), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.previewGeneration == generation, time.seconds.isFinite else { return }
                self.progressSlider.doubleValue = time.seconds
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.previewGeneration == generation else { return }
                self.progressSlider.doubleValue = self.movieDuration
                self.playButton.title = "重播"
            }
        }
        spinner.stopAnimation(nil)
        statusLabel.stringValue = "整段预览"
        playButton.title = "暂停"
        player.play()
    }

    private func clearMovie() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        movieLayer.player = nil
        player = nil
        if let movieDirectory { try? FileManager.default.removeItem(at: movieDirectory) }
        movieDirectory = nil
        playButton.title = "播放"
        playButton.isEnabled = false
        progressSlider.doubleValue = 0
        progressSlider.isEnabled = false
    }

    @objc private func togglePlayback() {
        guard let player else { return }
        if player.rate != 0 {
            player.pause()
            playButton.title = "播放"
        } else {
            if player.currentTime().seconds >= movieDuration - 0.001 {
                player.seek(to: .zero)
            }
            playButton.title = "暂停"
            player.play()
        }
    }

    @objc private func seekPlayback() {
        guard let player else { return }
        player.pause()
        playButton.title = "播放"
        let time = CMTime(seconds: min(progressSlider.doubleValue, lastFrameTime), preferredTimescale: 600_000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func applyPreviewImages(_ images: [NSImage?]) {
        let labels = ["前段", "中段", "后段"]
        let slots = previewStack.arrangedSubviews
        for (i, slot) in slots.enumerated() {
            guard let stack = slot as? NSStackView else { continue }
            let checker = stack.arrangedSubviews.first as? CheckerboardImageView
            let label = stack.arrangedSubviews.last as? NSTextField
            label?.stringValue = labels[safe: i] ?? "预览"
            checker?.image = images.indices.contains(i) ? images[i] : nil
        }
    }
}

private final class CheckerboardImageView: NSView {
    var videoLayer: AVPlayerLayer? {
        didSet {
            oldValue?.removeFromSuperlayer()
            if let videoLayer { layer?.addSublayer(videoLayer) }
            layoutVideo()
        }
    }

    var videoSize = CGSize.zero {
        didSet { layoutVideo() }
    }

    override func layout() {
        super.layout()
        layoutVideo()
    }

    private func layoutVideo() {
        guard let videoLayer, videoSize.width > 0, videoSize.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
        CATransaction.commit()
    }

    var image: NSImage? {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let tile: CGFloat = 10
        for y in stride(from: 0, to: bounds.height, by: tile) {
            for x in stride(from: 0, to: bounds.width, by: tile) {
                let odd = Int((x + y) / tile) % 2 == 0
                (odd ? NSColor.gray.withAlphaComponent(0.25) : NSColor.gray.withAlphaComponent(0.12)).setFill()
                NSRect(x: x, y: y, width: tile, height: tile).fill()
            }
        }
        guard let image else { return }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let drawSize = NSSize(width: size.width * scale, height: size.height * scale)
        let origin = NSPoint(
            x: (bounds.width - drawSize.width) / 2,
            y: (bounds.height - drawSize.height) / 2
        )
        image.draw(in: NSRect(origin: origin, size: drawSize), from: .zero, operation: .sourceOver, fraction: 1)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
