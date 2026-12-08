import AppKit
import DesktopPetCore

extension TeleportEffectStyle {
    var title: String {
        switch self {
        case .particles: return "化灰"
        case .beam: return "老电视"
        case .blink: return "闪现"
        case .pixel: return "像素块"
        case .smear: return "拉丝"
        case .scanline: return "扫描线"
        case .ink: return "墨滴"
        case .develop: return "显影"
        case .swarm: return "像素洪流"
        }
    }
}

private extension TravelMiddle {
    var title: String {
        switch self {
        case .none: return "无"
        case .comet: return "彗星光痕"
        case .cloud: return "筋斗云"
        case .vortex: return "妖风缠绕"
        case .shadowHops: return "残影连跳"
        }
    }
}

@MainActor
enum PetPreferenceSheets {
    static func editShortcut(in parent: NSWindow, current: VisibilityShortcut?, save: @escaping (VisibilityShortcut?) -> Void) {
        let alert = NSAlert()
        alert.messageText = "显示 / 隐藏宠物的全局快捷键"
        let status = current.map { "当前快捷键为 \($0.title)。" } ?? "当前已停用。"
        alert.informativeText = status + "选择修饰键和主键后，可在其他应用中切换宠物显隐。"
        let selected = current ?? .standard
        let modifiers = VisibilityShortcut.modifierChoices.map { choice in
            let button = NSButton(checkboxWithTitle: choice.symbol, target: nil, action: nil)
            button.state = selected.modifiers & choice.mask != 0 ? .on : .off
            return button
        }
        let key = NSPopUpButton()
        for choice in VisibilityShortcut.keys {
            key.addItem(withTitle: choice.label)
            key.lastItem?.tag = choice.code
        }
        key.selectItem(withTag: Int(selected.keyCode))
        let row = NSStackView(views: modifiers + [key])
        row.spacing = 12
        row.frame.size = row.fittingSize
        alert.accessoryView = row
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        if current != nil { alert.addButton(withTitle: "停用快捷键") }
        alert.beginSheetModal(for: parent) { response in
            if response == .alertThirdButtonReturn { save(nil) }
            guard response == .alertFirstButtonReturn else { return }
            var mask: UInt32 = 0
            for (choice, button) in zip(VisibilityShortcut.modifierChoices, modifiers) where button.state == .on {
                mask |= choice.mask
            }
            save(VisibilityShortcut(keyCode: UInt32(key.selectedTag()), modifiers: mask))
        }
    }

    static func editEffects(in parent: NSWindow, current: RandomTeleportEffects, save: @escaping (RandomTeleportEffects) -> Void) {
        let alert = NSAlert()
        alert.messageText = "随机隐现特效"
        alert.informativeText = "只在自动隐现时使用。取消全部出入场特效后，宠物仍会直接消失并在新位置出现。"
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8

        func checkboxes<T: Hashable>(_ choices: [T], title: KeyPath<T, String>, selected: Set<T>) -> [(T, NSButton)] {
            let controls = choices.map { choice in
                let button = NSButton(checkboxWithTitle: choice[keyPath: title], target: nil, action: nil)
                button.state = selected.contains(choice) ? .on : .off
                return (choice, button)
            }
            for start in stride(from: 0, to: controls.count, by: 3) {
                let row = NSStackView(views: controls[start..<min(start + 3, controls.count)].map { $0.1 })
                for button in row.arrangedSubviews { button.widthAnchor.constraint(equalToConstant: 96).isActive = true }
                column.addArrangedSubview(row)
            }
            return controls
        }
        column.addArrangedSubview(NSTextField(labelWithString: "出入场特效"))
        let styles = checkboxes(TeleportEffectStyle.allCases, title: \.title, selected: current.styles)
        column.addArrangedSubview(NSTextField(labelWithString: "途中动画（搭配兼容的出入场特效）"))
        let middles = checkboxes(TravelMiddle.allCases.filter { $0 != .none }, title: \.title, selected: current.middles)
        column.frame.size = column.fittingSize
        alert.accessoryView = column
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: parent) { response in
            guard response == .alertFirstButtonReturn else { return }
            save(RandomTeleportEffects(styles: Set(styles.filter { $0.1.state == .on }.map { $0.0 }),
                                       middles: Set(middles.filter { $0.1.state == .on }.map { $0.0 })))
        }
    }
}
