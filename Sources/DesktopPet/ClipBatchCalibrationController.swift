import AppKit

@MainActor
final class ClipBatchCalibrationController {
    var onChanged: (() -> Void)?
    var onStatus: ((String) -> Void)?
    private let store: LibraryStore
    private(set) var busy = false
    private var undoBatch: (before: [String: FirstFrameCalibrationAnalyzer.Alignment], applied: [PetClip])?
    var canUndo: Bool { undoBatch != nil }

    init(store: LibraryStore) { self.store = store }

    func align(reference: PetClip) {
        guard !busy else { return }
        let clips = store.state.clips
        let threshold = store.state.autoLinkThreshold
        busy = true
        onStatus?("正在对齐…")
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try FirstFrameCalibrationAnalyzer.analyze(reference: reference, clips: clips, threshold: threshold) }
            }.value
            busy = false
            switch result {
            case .failure(let error):
                onStatus?(error.localizedDescription)
            case .success(let batch):
                guard store.state.autoLinkThreshold == threshold else {
                    onStatus?("相似度阈值已更改，请重新对齐。")
                    return
                }
                if !batch.changes.isEmpty {
                    let changed = clips.filter { batch.changes[$0.id] != nil }
                    if let error = store.applyClipAlignments(batch.changes, expected: changed + [reference]) {
                        store.consumeLastError(ifMatching: error)
                        onStatus?(error)
                        return
                    }
                    undoBatch = (Dictionary(uniqueKeysWithValues: changed.map { ($0.id, .init(clip: $0)) }),
                                 changed.compactMap { store.clip(id: $0.id) })
                    onChanged?()
                }
                onStatus?("已对齐 \(batch.changes.count) · 原已对齐 \(batch.unchanged) · 跳过 \(batch.skipped)")
            }
        }
    }

    func undo() {
        guard !busy, let batch = undoBatch else { return }
        if let error = store.applyClipAlignments(batch.before, expected: batch.applied) {
            store.consumeLastError(ifMatching: error)
            onStatus?(error)
            return
        }
        undoBatch = nil
        onChanged?()
        onStatus?("已撤销 \(batch.before.count) 个片段的对齐")
    }
}
