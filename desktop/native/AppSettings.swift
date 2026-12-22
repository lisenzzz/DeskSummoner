import AppKit
import Carbon
import Foundation

enum AnimationVersion: String, CaseIterable, Equatable {
    case full
    case quick

    var displayName: String {
        switch self {
        case .full: return "完整版"
        case .quick: return "精简版"
        }
    }
}

enum ClickSoundSlot: String, CaseIterable, Equatable {
    case select
    case cancel

    var displayName: String {
        switch self {
        case .select: return "点选音效"
        case .cancel: return "取消音效"
        }
    }
}

enum ClickSoundKind: String, CaseIterable, Equatable {
    case select
    case cancel
    case mode
    case merge
}

struct CustomSoundMetadata: Equatable {
    let managedFileName: String
    let format: String
    let durationMs: Int

    var shortStatus: String {
        let seconds = Double(durationMs) / 1000.0
        return String(format: "自定义（%@ · %.2fs）", format, seconds)
    }
}

struct HotkeyConfig: Equatable {
    static let allowedCarbonModifierMask: UInt32 = UInt32(controlKey | optionKey | shiftKey | cmdKey)
    static let defaultShortcut = HotkeyConfig(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(controlKey | optionKey)
    )

    let keyCode: UInt32
    let carbonModifiers: UInt32

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers & Self.allowedCarbonModifierMask
    }

    var modifierCount: Int {
        var count = 0
        if carbonModifiers & UInt32(controlKey) != 0 { count += 1 }
        if carbonModifiers & UInt32(optionKey) != 0 { count += 1 }
        if carbonModifiers & UInt32(shiftKey) != 0 { count += 1 }
        if carbonModifiers & UInt32(cmdKey) != 0 { count += 1 }
        return count
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    var displayString: String {
        var parts = ""
        if carbonModifiers & UInt32(controlKey) != 0 { parts += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { parts += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { parts += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { parts += "⌘" }
        parts += HotkeyValidator.keyDisplayName(for: keyCode) ?? "Key(\(keyCode))"
        return parts
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        let relevant = flags.intersection([.control, .option, .shift, .command])
        var carbon: UInt32 = 0
        if relevant.contains(.control) { carbon |= UInt32(controlKey) }
        if relevant.contains(.option) { carbon |= UInt32(optionKey) }
        if relevant.contains(.shift) { carbon |= UInt32(shiftKey) }
        if relevant.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon
    }
}

enum HotkeyValidationError: LocalizedError, Equatable {
    case modifierOnlyKey
    case reservedNavigationKey
    case unsupportedKey
    case insufficientModifiers
    case reservedSystemShortcut(String)

    var errorDescription: String? {
        switch self {
        case .modifierOnlyKey:
            return "请按下修饰键加一个普通按键，不能只按修饰键。"
        case .reservedNavigationKey:
            return "Esc 和 Enter / Return 已固定用于退出与发动，不能作为全局快捷键。"
        case .unsupportedKey:
            return "不支持该按键，请改用空格、字母、数字、方向键或 F1–F12。"
        case .insufficientModifiers:
            return "请至少使用两个修饰键（如 ⌃⌥、⌃⇧、⌘⇧），避免覆盖常用单修饰快捷键。"
        case .reservedSystemShortcut(let label):
            return "\(label) 为 macOS 常用系统快捷键，请换用其他组合。"
        }
    }
}

enum HotkeyValidator {
    private static let modifierOnlyKeyCodes: Set<UInt32> = [
        UInt32(kVK_Command), UInt32(kVK_RightCommand),
        UInt32(kVK_Shift), UInt32(kVK_RightShift),
        UInt32(kVK_Option), UInt32(kVK_RightOption),
        UInt32(kVK_Control), UInt32(kVK_RightControl),
        UInt32(kVK_CapsLock), UInt32(kVK_Function)
    ]

    private static let reservedNavigationKeyCodes: Set<UInt32> = [
        UInt32(kVK_Escape), UInt32(kVK_Return), UInt32(kVK_ANSI_KeypadEnter)
    ]

    private static let allowedKeyNames: [UInt32: String] = [
        UInt32(kVK_Space): "Space",
        UInt32(kVK_Tab): "Tab",
        UInt32(kVK_Delete): "⌫",
        UInt32(kVK_ForwardDelete): "⌦",
        UInt32(kVK_LeftArrow): "←",
        UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑",
        UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_D): "D",
        UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H",
        UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O", UInt32(kVK_ANSI_P): "P",
        UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T",
        UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
        UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7",
        UInt32(kVK_ANSI_8): "8", UInt32(kVK_ANSI_9): "9",
        UInt32(kVK_ANSI_Minus): "-", UInt32(kVK_ANSI_Equal): "=",
        UInt32(kVK_ANSI_LeftBracket): "[", UInt32(kVK_ANSI_RightBracket): "]",
        UInt32(kVK_ANSI_Backslash): "\\", UInt32(kVK_ANSI_Semicolon): ";",
        UInt32(kVK_ANSI_Quote): "'", UInt32(kVK_ANSI_Comma): ",",
        UInt32(kVK_ANSI_Period): ".", UInt32(kVK_ANSI_Slash): "/", UInt32(kVK_ANSI_Grave): "`",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
        UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
        UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12"
    ]

    private static let reservedSystemShortcuts: [HotkeyConfig] = [
        HotkeyConfig(keyCode: UInt32(kVK_ANSI_3), carbonModifiers: UInt32(cmdKey | shiftKey)),
        HotkeyConfig(keyCode: UInt32(kVK_ANSI_4), carbonModifiers: UInt32(cmdKey | shiftKey)),
        HotkeyConfig(keyCode: UInt32(kVK_ANSI_5), carbonModifiers: UInt32(cmdKey | shiftKey)),
        HotkeyConfig(keyCode: UInt32(kVK_ANSI_Q), carbonModifiers: UInt32(controlKey | cmdKey)),
        HotkeyConfig(keyCode: UInt32(kVK_ANSI_Q), carbonModifiers: UInt32(cmdKey | shiftKey)),
        HotkeyConfig(keyCode: UInt32(kVK_ANSI_Q), carbonModifiers: UInt32(cmdKey | optionKey | shiftKey)),
        HotkeyConfig(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(controlKey | cmdKey)),
        HotkeyConfig(keyCode: UInt32(kVK_Space), carbonModifiers: UInt32(cmdKey | optionKey)),
        HotkeyConfig(keyCode: UInt32(kVK_ANSI_F), carbonModifiers: UInt32(controlKey | cmdKey))
    ]

    static func keyDisplayName(for keyCode: UInt32) -> String? {
        allowedKeyNames[keyCode]
    }

    static func validate(_ config: HotkeyConfig) -> Result<HotkeyConfig, HotkeyValidationError> {
        if modifierOnlyKeyCodes.contains(config.keyCode) {
            return .failure(.modifierOnlyKey)
        }
        if reservedNavigationKeyCodes.contains(config.keyCode) {
            return .failure(.reservedNavigationKey)
        }
        guard allowedKeyNames[config.keyCode] != nil else {
            return .failure(.unsupportedKey)
        }
        guard config.modifierCount >= 2 else {
            return .failure(.insufficientModifiers)
        }
        if reservedSystemShortcuts.contains(config) {
            return .failure(.reservedSystemShortcut(config.displayString))
        }
        return .success(config)
    }
}

final class SettingsStore {
    private enum Key {
        static let hotkeyKeyCode = "summonping.hotkey.keyCode"
        static let hotkeyModifiers = "summonping.hotkey.modifiers"
        static let version = "summonping.version"
        static let muted = "summonping.muted"
        static let clickSoundEnabled = "summonping.clickSound.enabled"

        static func customFile(_ slot: ClickSoundSlot) -> String { "summonping.clickSound.\(slot.rawValue).file" }
        static func customFormat(_ slot: ClickSoundSlot) -> String { "summonping.clickSound.\(slot.rawValue).format" }
        static func customDurationMs(_ slot: ClickSoundSlot) -> String { "summonping.clickSound.\(slot.rawValue).durationMs" }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hotkey: HotkeyConfig {
        get {
            guard let codeNum = defaults.object(forKey: Key.hotkeyKeyCode) as? NSNumber,
                  let modNum = defaults.object(forKey: Key.hotkeyModifiers) as? NSNumber else {
                return .defaultShortcut
            }
            let candidate = HotkeyConfig(keyCode: codeNum.uint32Value, carbonModifiers: modNum.uint32Value)
            switch HotkeyValidator.validate(candidate) {
            case .success(let valid): return valid
            case .failure: return .defaultShortcut
            }
        }
        set {
            defaults.set(NSNumber(value: newValue.keyCode), forKey: Key.hotkeyKeyCode)
            defaults.set(NSNumber(value: newValue.carbonModifiers), forKey: Key.hotkeyModifiers)
        }
    }

    var version: AnimationVersion {
        get {
            guard let raw = defaults.string(forKey: Key.version), let parsed = AnimationVersion(rawValue: raw) else {
                return .full
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.version)
        }
    }

    var muted: Bool {
        get { (defaults.object(forKey: Key.muted) as? Bool) ?? false }
        set { defaults.set(newValue, forKey: Key.muted) }
    }

    var clickSoundEnabled: Bool {
        get { (defaults.object(forKey: Key.clickSoundEnabled) as? Bool) ?? true }
        set { defaults.set(newValue, forKey: Key.clickSoundEnabled) }
    }

    func customSound(for slot: ClickSoundSlot) -> CustomSoundMetadata? {
        guard let file = defaults.string(forKey: Key.customFile(slot)), !file.isEmpty else {
            return nil
        }
        // Only accept a bare managed filename with no path traversal.
        guard !file.contains("/"), !file.contains("\\"), !file.contains("..") else {
            return nil
        }
        let format = defaults.string(forKey: Key.customFormat(slot)) ?? "AUDIO"
        let durationMs = (defaults.object(forKey: Key.customDurationMs(slot)) as? NSNumber)?.intValue ?? 0
        return CustomSoundMetadata(managedFileName: file, format: format, durationMs: max(0, durationMs))
    }

    func setCustomSound(_ metadata: CustomSoundMetadata?, for slot: ClickSoundSlot) {
        if let metadata = metadata {
            defaults.set(metadata.managedFileName, forKey: Key.customFile(slot))
            defaults.set(metadata.format, forKey: Key.customFormat(slot))
            defaults.set(NSNumber(value: metadata.durationMs), forKey: Key.customDurationMs(slot))
        } else {
            defaults.removeObject(forKey: Key.customFile(slot))
            defaults.removeObject(forKey: Key.customFormat(slot))
            defaults.removeObject(forKey: Key.customDurationMs(slot))
        }
    }
}
