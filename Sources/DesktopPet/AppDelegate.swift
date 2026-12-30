import AppKit
import Carbon.HIToolbox
import DesktopPetCore

@main
enum DesktopPetMain {
    static func main() {
        if CommandLine.arguments.dropFirst().first == CrashReportArchive.argument {
            CrashReportArchive.watch()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var crashWatcher: Process?
    let store = LibraryStore()
    let engine = PlaylistEngine()

    private let mediaMigration = ClipMediaMigrationController()
    private var migrationMenuItem: NSMenuItem?
    private var statusItem: NSStatusItem?
    private var petWindow: PetWindowController?
    private var teleportController: TeleportController?
    private var libraryWindow: LibraryWindowController?
    private var hotKey: GlobalHotKey?
    private var visibilityHotKey: GlobalHotKey?
    private var visibilityShortcut = VisibilityShortcut.load()
    private let visibilityMenuItem = NSMenuItem()
    private var importProgressTimer: Timer?
    private var lastRendered: (String?, Int) = (nil, -1)
    private var wasImporting = false
    private let idleDisplaySleepController = IOKitIdleDisplaySleepController()
    private var idlePresentationTimer: Timer?
    private var currentIdlePresentationPhase: IdlePresentationPhase = .normal
    private var isRecoveringDisplaySleepSetting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        crashWatcher = CrashReportArchive.startWatcher()
        let powerMonitor = PlaybackPowerMonitor.shared
        engine.playbackIsSuspended = { powerMonitor.isSuspended }
        powerMonitor.changes.addObserver(self, selector: #selector(screenLockChanged),
                                         name: PlaybackPowerMonitor.lockDidChange, object: powerMonitor)
        powerMonitor.changes.addObserver(self, selector: #selector(playbackPowerChanged),
                                         name: PlaybackPowerMonitor.didChange, object: powerMonitor)
        engine.attach(store: store)

        let pet = PetWindowController(store: store, engine: engine)
        petWindow = pet
        engine.playbackTimeProvider = { [weak pet] id in pet?.videoPlaybackTime(for: id) }
        pet.showWindow(nil)

        let teleport = TeleportController(store: store, pet: pet, engine: engine)
        teleportController = teleport
        teleport.start()

        // —— Interactions & companions ——
        pet.onPetTapped = { [weak self] in
            self?.handlePetTapped()
        }
        hotKey = GlobalHotKey(
            keyCode: UInt32(kVK_ANSI_C),
            carbonModifiers: UInt32(controlKey | optionKey)
        ) { [weak self] in
            self?.summonPet()
        }
        if let visibilityShortcut { visibilityHotKey = registerVisibilityShortcut(visibilityShortcut) }
        setupStatusItem()
        if !UserDefaults.standard.bool(forKey: "minimizeWindowAfterLaunch") {
            openLibrary()
        }
        synchronizeIdleDisplaySleep()
        updateIdlePresentation()

        startMaintenanceTimers()

        engine.onFrameChanged = { [weak self] in
            // Keep rendering outside engine mutations: a failed frame can change playback.
            Task { @MainActor [weak self] in
                self?.syncPetFrame()
            }
        }
        syncPetFrame()

        NotificationCenter.default.addObserver(
            forName: .libraryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleLibraryChange()
            }
        }
        NotificationCenter.default.addObserver(
            forName: .idlePresentationSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleIdlePresentationSettingsChange()
            }
        }

        mediaMigration.onProgress = { [weak self] message in
            if let message { self?.migrationMenuItem?.title = message }
            self?.migrationMenuItem?.isHidden = message == nil
        }
        mediaMigration.onClipConverted = { [weak self] id in
            guard let self else { return }
            if self.engine.currentClipID == id { self.petWindow?.reloadVideo() }
        }
        mediaMigration.start(clips: store.state.clips)

        if store.state.clips.isEmpty {
            bootstrapSampleIfNeeded()
        } else if let id = store.state.playableClips.first?.id {
            engine.playClip(id: id)
        }
    }

    private func startMaintenanceTimers() {
        guard !PlaybackPowerMonitor.shared.isLocked else { return }
        idlePresentationTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateIdlePresentation()
            }
        }
        if let idlePresentationTimer {
            RunLoop.main.add(idlePresentationTimer, forMode: .common)
        }

        importProgressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollImportProgress()
            }
        }
        importProgressTimer?.tolerance = 0.05
        if let importProgressTimer {
            RunLoop.main.add(importProgressTimer, forMode: .common)
        }

    }

    private func bootstrapSampleIfNeeded() {
        let candidates = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("9bcc0714258818f2cbe70b24896a9fa7_raw.mp4"),
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("9bcc0714258818f2cbe70b24896a9fa7_raw.mp4")
        ]
        guard let sample = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return
        }
        Task {
            do {
                let staging = try store.prepareStaging(from: sample, displayName: "示例猫猫")
                _ = await store.commitImport(staging: staging, settings: .default)
            } catch {
                store.lastError = error.localizedDescription
            }
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            if let id = store.state.clips.first?.id {
                engine.playClip(id: id)
            }
        }
    }

    private func pollImportProgress() {
        guard !PlaybackPowerMonitor.shared.isLocked else { return }
        let importing = store.importProgress != nil
        if importing {
            libraryWindow?.tickImportProgress()
        } else if wasImporting {
            libraryWindow?.reload()
        }
        wasImporting = importing
    }

    private func handleLibraryChange() {
        teleportController?.syncFromStore()
        petWindow?.applyWindowFlags()
        if engine.currentClipID == nil, let id = store.state.playableClips.first?.id {
            engine.playClip(id: id)
        } else if let id = engine.currentClipID, store.clip(id: id) == nil {
            if engine.isPlayingOneShot {
                engine.cancelOneShotAndRestore(reason: .sourceInvalidated)
            } else if let next = store.state.playableClips.first?.id {
                engine.playClip(id: next)
            } else {
                engine.stop()
                petWindow?.refreshFrame()
            }
        } else if let id = engine.currentClipID,
                  let clip = store.clip(id: id),
                  engine.isPlayingOneShot,
                  !clip.tags.contains(ClipTag.cursorInteraction) {
            engine.cancelOneShotAndRestore(reason: .sourceInvalidated)
        } else if let id = engine.currentClipID,
                  store.clip(id: id)?.isCursorInteractionMaterial == true,
                  !engine.isPlayingOneShot {
            if let next = store.state.playableClips.first?.id {
                engine.playClip(id: next)
            } else {
                engine.stop()
                petWindow?.refreshFrame()
            }
        } else {
            engine.restartTimer()
            petWindow?.refreshFrame()
        }
    }

    private func handleIdlePresentationSettingsChange() {
        synchronizeIdleDisplaySleep()
        updateIdlePresentation(forceRefresh: true)
    }

    private func synchronizeIdleDisplaySleep() {
        guard !isRecoveringDisplaySleepSetting else { return }
        do {
            try idleDisplaySleepController.update(preferred: store.state.preventIdleDisplaySleep,
                                                  locked: PlaybackPowerMonitor.shared.isLocked)
        } catch {
            isRecoveringDisplaySleepSetting = true
            let previousLastError = store.lastError
            let saveError = store.update { $0.preventIdleDisplaySleep = false }
            isRecoveringDisplaySleepSetting = false
            if let saveError {
                if previousLastError == nil {
                    store.consumeLastError(ifMatching: saveError)
                }
                libraryWindow?.presentIdleSettingsSaveError(saveError)
            }
            libraryWindow?.refreshIdlePresentationControls()
            libraryWindow?.presentIdleDisplaySleepError(error.localizedDescription)
        }
    }

    @objc private func screenLockChanged() {
        let locked = PlaybackPowerMonitor.shared.isLocked
        synchronizeIdleDisplaySleep()
        if locked {
            idlePresentationTimer?.invalidate()
            idlePresentationTimer = nil
            importProgressTimer?.invalidate()
            importProgressTimer = nil
            teleportController?.stop()
            petWindow?.stopFling()
            engine.suspendTimer()
        } else {
            teleportController?.start()
            startMaintenanceTimers()
            pollImportProgress()
            updateIdlePresentation(forceRefresh: true)
        }
    }

    @objc private func playbackPowerChanged() {
        if PlaybackPowerMonitor.shared.isSuspended {
            store.flushPlaybackHistory()
            engine.suspendTimer()
        } else {
            engine.resumeTimer()
        }
    }

    private func updateIdlePresentation(forceRefresh: Bool = false) {
        guard !PlaybackPowerMonitor.shared.isLocked else { return }
        let rawIdle = HIDIdleTimeQuery.secondsSinceAnyInput { eventTypeRawValue in
            guard let eventType = CGEventType(rawValue: eventTypeRawValue) else { return 0 }
            return CGEventSource.secondsSinceLastEventType(
                .hidSystemState,
                eventType: eventType
            )
        }
        let phase = IdlePresentationPolicy.phase(
            idleSeconds: rawIdle,
            delay: store.state.manicIdleDelay
        )
        guard phase != currentIdlePresentationPhase else {
            if forceRefresh {
                petWindow?.refreshFrame()
            }
            return
        }
        currentIdlePresentationPhase = phase
        petWindow?.setIdlePresentationPhase(phase)
    }

    private func syncPetFrame() {
        let key = (engine.currentClipID, engine.currentFrameIndex)
        guard key != lastRendered else { return }
        lastRendered = key
        petWindow?.refreshFrame()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "cat.fill", accessibilityDescription: "Desktop Pet")
                ?? NSImage(systemSymbolName: "hare.fill", accessibilityDescription: "Desktop Pet")
        }
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "打开片段库", action: #selector(openLibrary), keyEquivalent: "l"))
        visibilityMenuItem.action = #selector(togglePet)
        visibilityMenuItem.target = self
        visibilityMenuItem.keyEquivalent = "p"
        updateVisibilityMenuTitle()
        menu.addItem(visibilityMenuItem)

        // Effect tuning: trigger any teleport style on demand, no dice.
        let previewMenu = NSMenu()
        for style in TeleportEffectStyle.allCases {
            let styleItem = NSMenuItem(title: style.title, action: #selector(previewTeleport(_:)), keyEquivalent: "")
            styleItem.target = self
            styleItem.representedObject = style.rawValue
            previewMenu.addItem(styleItem)
        }
        let randomItem = NSMenuItem(title: "随机风格", action: #selector(previewTeleport(_:)), keyEquivalent: "t")
        randomItem.target = self
        previewMenu.addItem(randomItem)
        let previewRoot = NSMenuItem(title: "预览隐现特效", action: nil, keyEquivalent: "")
        menu.addItem(previewRoot)
        menu.setSubmenu(previewMenu, for: previewRoot)

        let summonItem = NSMenuItem(title: "召唤到光标（⌃⌥C）", action: #selector(summonPet), keyEquivalent: "")
        summonItem.target = self
        menu.addItem(summonItem)

        menu.addItem(.separator())
        let migration = NSMenuItem(title: "升级旧片段为透明视频", action: #selector(retryMediaMigration), keyEquivalent: "")
        migration.isHidden = true
        migration.target = self
        migrationMenuItem = migration
        menu.addItem(migration)
        menu.addItem(NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    @objc private func previewTeleport(_ sender: NSMenuItem) {
        let style = (sender.representedObject as? String)
            .flatMap { TeleportEffectStyle(rawValue: $0) }
        teleportController?.previewTrip(style: style)
    }

    private func handlePetTapped() {
        let candidates = store.state.clips.filter {
            $0.tags.contains(ClipTag.petting) && !$0.isCursorInteractionMaterial
        }
        if let clip = candidates.randomElement() {
            engine.playClip(id: clip.id)
        }
        teleportController?.showBubble(candidates.isEmpty ? "喵？" : "咕噜咕噜～")
    }

    @objc private func summonPet() {
        teleportController?.summonToCursor()
        updateVisibilityMenuTitle()
    }

    @objc func openLibrary() {
        if let libraryWindow {
            libraryWindow.showWindow(nil)
            libraryWindow.reload()
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let wc = LibraryWindowController(store: store, engine: engine)
        wc.changeVisibilityShortcut = { [weak self] shortcut in
            self?.changeVisibilityShortcut(shortcut)
        }
        libraryWindow = wc
        wc.showWindow(nil)
        wc.reload()
        wc.window?.center()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func registerVisibilityShortcut(_ shortcut: VisibilityShortcut) -> GlobalHotKey? {
        GlobalHotKey(keyCode: shortcut.keyCode, carbonModifiers: shortcut.modifiers, exclusive: true) { [weak self] in
            self?.togglePet()
        }
    }

    private func changeVisibilityShortcut(_ shortcut: VisibilityShortcut?) -> String? {
        if let shortcut {
            guard shortcut.isValid else { return "请选择至少一个修饰键，并避开召唤快捷键 ⌃⌥C。" }
            if shortcut == visibilityShortcut, visibilityHotKey != nil { return nil }
            guard let binding = registerVisibilityShortcut(shortcut) else {
                return "系统无法注册 \(shortcut.title)，请换一组快捷键。"
            }
            visibilityHotKey = binding
        } else {
            visibilityHotKey = nil
        }
        visibilityShortcut = shortcut
        VisibilityShortcut.save(shortcut)
        updateVisibilityMenuTitle()
        return nil
    }

    private func updateVisibilityMenuTitle() {
        var title = petWindow?.window?.isVisible == true ? "隐藏宠物" : "显示宠物"
        if let shortcut = visibilityShortcut {
            title += visibilityHotKey == nil ? "（\(shortcut.title) 未注册）" : "（\(shortcut.title)）"
        }
        visibilityMenuItem.title = title
    }

    @objc func togglePet() {
        guard let window = petWindow?.window else { return }
        if window.isVisible {
            window.orderOut(nil)
            teleportController?.setPetVisible(false)
        } else {
            window.orderFront(nil)
            teleportController?.setPetVisible(true)
        }
        updateVisibilityMenuTitle()
    }

    @objc private func retryMediaMigration() {
        mediaMigration.start(clips: store.state.clips)
    }

    @objc func quit() {
        teleportController?.stop()
        do {
            try idleDisplaySleepController.setEnabled(false)
        } catch {
            NSLog("DesktopPet: %@", error.localizedDescription)
        }
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.flushPlaybackHistory()
        if let crashWatcher, crashWatcher.isRunning { crashWatcher.terminate() }
        idlePresentationTimer?.invalidate()
        idlePresentationTimer = nil
        do {
            try idleDisplaySleepController.setEnabled(false)
        } catch {
            NSLog("DesktopPet: %@", error.localizedDescription)
        }
    }
}
