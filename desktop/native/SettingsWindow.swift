import AppKit
import UniformTypeIdentifiers

/// Standard AppKit preferences, independent of the transparent selection panel.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private unowned let host: DesktopApp
    private let shortcut = NSButton(title: "", target: nil, action: nil)
    private let restore = NSButton(title: "恢复默认", target: nil, action: nil)
    private let shortcutNote = NSTextField(wrappingLabelWithString: "")
    private let version = NSSegmentedControl(labels: ["完整版", "精简版"], trackingMode: .selectOne, target: nil, action: nil)
    private let mute = NSSwitch()
    private let click = NSSwitch()
    private let login = NSSwitch()
    private let loginNote = NSTextField(wrappingLabelWithString: "")
    private var soundNotes: [ClickSoundSlot: NSTextField] = [:]
    private var soundPreviews: [ClickSoundSlot: NSButton] = [:]
    private var recording = false
    private var feedback: String?
    private var feedbackError = false

    init(host: DesktopApp) {
        self.host = host
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 568, height: 522),
            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "召唤师 · DeskSummoner 设置"
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        super.init(window: panel)
        panel.delegate = self
        buildUI(in: panel)
        panel.center()
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { setRecording(false) }
    func windowDidResignKey(_ notification: Notification) { if recording { setRecording(false) } }

    func handleRecording(_ event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown else { return false }
        if event.isARepeat { return true }
        if event.keyCode == 53 {
            feedback = "已取消录制，保留原快捷键。"; feedbackError = false
            setRecording(false); return true
        }
        let config = HotkeyConfig(keyCode: UInt32(event.keyCode),
            carbonModifiers: HotkeyConfig.carbonModifiers(from: event.modifierFlags))
        if case .failure(let reason) = HotkeyValidator.validate(config) {
            feedback = reason.localizedDescription; feedbackError = true
            refresh(); return true
        }
        applyShortcut(config)
        return true
    }

    private func setRecording(_ value: Bool) {
        recording = value; host.hotkeys?.isRecording = value
        if value { feedback = nil; feedbackError = false }
        refresh()
    }

    func retainCurrentShortcut() {
        guard recording else { return }
        feedback = "已保留当前快捷键。"; feedbackError = false; setRecording(false)
    }

    private func applyShortcut(_ candidate: HotkeyConfig) {
        if let result = host.updateShortcut(candidate) {
            feedback = result; feedbackError = true
        } else {
            feedback = "快捷键已保存。"; feedbackError = false
        }
        setRecording(false)
    }

    func refresh() {
        shortcut.title = recording ? "请按下组合键…" : host.settings.hotkey.displayString
        shortcut.toolTip = recording ? "按下组合键，或按 Esc 停止录制" : "单击录制新快捷键"
        shortcutNote.stringValue = feedback ?? (recording
            ? "至少两个修饰键与一个普通按键；Esc 取消录制。"
            : (host.registration == 0
                ? "至少两个修饰键；Esc 退出，Enter 发动。"
                : "当前全局快捷键不可用（\(host.registration)），请录制其他组合。"))
        shortcutNote.textColor = (feedbackError || (!recording && feedback == nil && host.registration != 0))
            ? .systemRed : .secondaryLabelColor
        version.selectedSegment = host.settings.version == .full ? 0 : 1
        mute.state = host.settings.muted ? .on : .off
        click.state = host.settings.clickSoundEnabled ? .on : .off
        refreshLoginStatus()
        for slot in ClickSoundSlot.allCases {
            soundNotes[slot]?.stringValue = host.clickCues.status(for: slot)
            soundPreviews[slot]?.isEnabled = !host.settings.muted
            soundPreviews[slot]?.toolTip = host.settings.muted ? "关闭全局静音后可试听" : "试听此音效"
        }
    }

    func refreshLoginStatus() {
        let state: NSControl.StateValue = host.loginItem.requested ? .on : .off
        if login.state != state { login.state = state }
        let note = host.loginItem.failure ?? host.loginItem.statusText
        if loginNote.stringValue != note { loginNote.stringValue = note }
        loginNote.textColor = host.loginItem.failure == nil ? .secondaryLabelColor : .systemRed
    }

    private func buildUI(in panel: NSWindow) {
        let content = NSView()
        panel.contentView = content
        let root = NSStackView()
        root.orientation = .vertical; root.alignment = .leading; root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -18)
        ])
        func append(_ view: NSView, spacing: CGFloat? = nil) {
            root.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
            if let spacing = spacing { root.setCustomSpacing(spacing, after: view) }
        }
        func label(_ text: String, small: Bool = false) -> NSTextField {
            let result = NSTextField(labelWithString: text)
            result.font = small ? .systemFont(ofSize: 11, weight: .semibold) : .systemFont(ofSize: 13, weight: .medium)
            if small { result.textColor = .secondaryLabelColor }
            return result
        }
        func paragraph(_ field: NSTextField) -> NSTextField {
            field.font = .systemFont(ofSize: 11)
            field.textColor = .secondaryLabelColor
            field.maximumNumberOfLines = 0
            return field
        }
        func note(_ text: String) -> NSTextField { paragraph(NSTextField(wrappingLabelWithString: text)) }
        func line() -> NSBox { let separator = NSBox(); separator.boxType = .separator; return separator }
        func horizontal(_ items: [NSView]) -> NSStackView {
            let row = NSStackView(views: items)
            row.orientation = .horizontal; row.alignment = .centerY; row.spacing = 7
            return row
        }
        func row(_ title: String, _ controls: [NSView], detail: NSTextField? = nil) -> NSStackView {
            let titleLabel = label(title)
            let left = NSStackView(views: [titleLabel] + (detail.map { [$0] } ?? []))
            left.orientation = .vertical; left.alignment = .leading; left.spacing = 3
            if let detail = detail {
                detail.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
            }
            left.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let space = NSView()
            space.setContentHuggingPriority(.defaultLow, for: .horizontal)
            space.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let right = horizontal(controls)
            right.setContentHuggingPriority(.required, for: .horizontal)
            right.setContentCompressionResistancePriority(.required, for: .horizontal)
            return horizontal([left, space, right])
        }
        func configure(_ button: NSButton, action: Selector) {
            button.target = self; button.action = action; button.bezelStyle = .rounded
        }
        func configureSwitch(_ toggle: NSSwitch, title: String, action: Selector) {
            toggle.target = self; toggle.action = action; toggle.setAccessibilityLabel(title)
        }

        let title = NSTextField(labelWithString: "召唤师 · DeskSummoner")
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        let subtitle = note("桌面召唤 · 常驻菜单栏。点选后发动，执行对应的真实桌面操作。")
        let header = NSStackView(views: [title, subtitle])
        header.orientation = .vertical; header.alignment = .leading; header.spacing = 4
        append(header, spacing: 16)
        append(label("操作", small: true), spacing: 6)
        configure(shortcut, action: #selector(recordShortcut))
        shortcut.setAccessibilityLabel("录制全局快捷键")
        shortcut.widthAnchor.constraint(greaterThanOrEqualToConstant: 125).isActive = true
        configure(restore, action: #selector(restoreShortcut))
        append(row("全局快捷键", [shortcut, restore], detail: paragraph(shortcutNote)))
        version.target = self; version.action = #selector(changeVersion)
        version.setAccessibilityLabel("演出版本")
        append(row("演出版本", [version], detail: note("选择下一次召唤的演出长度。")))
        append(line(), spacing: 10)
        append(label("声音", small: true), spacing: 7)
        configureSwitch(mute, title: "全局静音", action: #selector(changeMute))
        append(row("全局静音", [mute], detail: note("关闭所有演出声与点选声。")))
        configureSwitch(click, title: "点选音效", action: #selector(changeClick))
        append(row("点选音效", [click], detail: note("独立控制点选、取消等操作反馈。")))
        for slot in ClickSoundSlot.allCases {
            let statusField = note(host.clickCues.status(for: slot))
            soundNotes[slot] = statusField
            let play = NSButton(title: "试听", target: self, action: #selector(previewSound(_:)))
            let select = NSButton(title: "导入…", target: self, action: #selector(importSound(_:)))
            let reset = NSButton(title: "恢复默认", target: self, action: #selector(resetSound(_:)))
            let tag = slot == .select ? 0 : 1
            for button in [play, select, reset] {
                button.tag = tag; button.bezelStyle = .rounded
                button.setAccessibilityLabel("\(slot.displayName) · \(button.title)")
            }
            soundPreviews[slot] = play
            append(row(slot == .select ? "选中" : "取消选中", [play, select, reset], detail: statusField))
        }
        append(line(), spacing: 10)
        append(label("启动", small: true), spacing: 6)
        configureSwitch(login, title: "登录时启动", action: #selector(changeLogin))
        append(row("登录时启动", [login], detail: paragraph(loginNote)))
    }

    @objc private func recordShortcut() { setRecording(!recording) }
    @objc private func restoreShortcut() { applyShortcut(.defaultShortcut) }
    @objc private func changeVersion() { host.setVersion(version.selectedSegment == 0 ? .full : .quick) }
    @objc private func changeMute() { host.setMuted(mute.state == .on) }
    @objc private func changeClick() { host.setClickSoundEnabled(click.state == .on) }
    @objc private func changeLogin() { host.setLoginEnabled(login.state == .on) }
    private func slot(_ button: NSButton) -> ClickSoundSlot { button.tag == 0 ? .select : .cancel }

    @objc private func previewSound(_ sender: NSButton) {
        if !host.clickCues.preview(slot(sender)) { showError("无法试听此音效。请检查全局静音和音频文件。") }
        host.save("selection-sound-preview")
    }
    @objc private func importSound(_ sender: NSButton) {
        let target = slot(sender)
        let picker = NSOpenPanel()
        picker.title = "导入\(target.displayName)"
        picker.message = "选取您拥有使用权限的短音效文件（WAV、MP3、M4A）。"
        picker.canChooseFiles = true; picker.canChooseDirectories = false; picker.allowsMultipleSelection = false
        picker.allowedContentTypes = ["wav", "mp3", "m4a"].compactMap { UTType(filenameExtension: $0) }
        guard let parent = window else { return }
        picker.beginSheetModal(for: parent) { [weak self] response in
            guard let self = self, response == .OK, let url = picker.url else { return }
            do { try self.host.clickCues.importSound(url, for: target) }
            catch { self.showError(error.localizedDescription) }
            self.refresh(); self.host.save("selection-sound-import")
        }
    }
    @objc private func resetSound(_ sender: NSButton) {
        do { try host.clickCues.resetSound(for: slot(sender)) }
        catch { showError(error.localizedDescription) }
        refresh(); host.save("selection-sound-reset")
    }
    private func showError(_ message: String) {
        guard let window = window else { return }
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = "无法完成音效操作"; alert.informativeText = message
        alert.addButton(withTitle: "好"); alert.beginSheetModal(for: window)
    }
}
