import Foundation
import Carbon

/// Isolated defaults and validation checks; no window, Carbon registration or login-item changes.
enum SettingsChecks {
    static func selfTest() -> [String: Any] {
        let suite = "SummonPing.SettingsSelfTest.\(UUID().uuidString)"
        let isolated = UserDefaults(suiteName: suite)!
        defer { isolated.removePersistentDomain(forName: suite) }
        let initial = SettingsStore(defaults: isolated)
        var tests: [String: Bool] = [:]
        tests["defaults"] = initial.hotkey == .defaultShortcut && initial.version == .full && !initial.muted && initial.clickSoundEnabled
        tests["default_display"] = initial.hotkey.displayString == "⌃⌥Space"
        let alternate = HotkeyConfig(keyCode: UInt32(kVK_ANSI_R), carbonModifiers: UInt32(controlKey | shiftKey))
        initial.hotkey = alternate; initial.version = .quick; initial.muted = true; initial.clickSoundEnabled = false
        let restored = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        tests["persisted_settings"] = restored.hotkey == alternate && restored.version == .quick && restored.muted && !restored.clickSoundEnabled
        let config = { (key: Int, mods: Int) in HotkeyConfig(keyCode: UInt32(key), carbonModifiers: UInt32(mods)) }
        func valid(_ value: HotkeyConfig) -> Bool { if case .success = HotkeyValidator.validate(value) { return true }; return false }
        tests["two_modifiers_required"] = !valid(config(kVK_ANSI_R, controlKey)) && valid(alternate)
        tests["escape_return_reserved"] = !valid(config(kVK_Escape, controlKey | optionKey)) &&
            !valid(config(kVK_Return, controlKey | optionKey)) && !valid(config(kVK_ANSI_KeypadEnter, controlKey | optionKey))
        tests["modifier_only_rejected"] = !valid(config(kVK_Shift, controlKey | optionKey))
        tests["system_shortcut_rejected"] = !valid(config(kVK_ANSI_4, cmdKey | shiftKey))
        tests["unknown_key_rejected"] = !valid(config(0xffff, controlKey | optionKey))
        isolated.set(kVK_Escape, forKey: "summonping.hotkey.keyCode")
        tests["invalid_storage_uses_default"] = restored.hotkey == .defaultShortcut
        restored.hotkey = .defaultShortcut
        tests["restore_default"] = restored.hotkey == .defaultShortcut
        precondition(tests.values.allSatisfy { $0 }, "Settings self-test failed: \(tests)")
        return ["checks": tests, "pass": tests.values.allSatisfy { $0 }, "count": tests.count]
    }
}
