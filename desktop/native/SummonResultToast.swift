import AppKit

/// A brief, click-through receipt on the same desktop. No separate selection
/// window, focus transfer, modal confirmation, or persistent clutter.
@MainActor
final class SummonResultToast: NSObject {
    private var panel: NSPanel?
    private var timeout: DispatchWorkItem?
    private var generation = 0
    private var primaryAction: (() -> Void)?

    func hide() {
        generation += 1
        timeout?.cancel(); timeout = nil
        primaryAction = nil
        panel?.orderOut(nil)
    }

    func show(_ receipt: DesktopActionReceipt, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        hide()
        primaryAction = action
        let partial = receipt.successful > 0 && !receipt.passed
        let tint = receipt.passed ? NSColor.systemMint : (partial ? .systemOrange : .systemRed)
        let symbolName = receipt.passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        let visible = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        guard visible.width > 0, visible.height > 0 else { return }
        let width = min(CGFloat(390), visible.width - 24)
        guard width >= 150 else { return }
        let height: CGFloat = 65
        let mouse = NSEvent.mouseLocation
        let x = min(max(visible.minX + 12, mouse.x + 15), visible.maxX - width - 12)
        let y = min(max(visible.minY + 12, mouse.y - height - 20), visible.maxY - height - 12)
        let rect = NSRect(x: x, y: y, width: width, height: height)
        let p: NSPanel
        if let panel { p = panel } else {
            p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel = p
        }
        let hasAction = actionTitle != nil && action != nil
        p.ignoresMouseEvents = !hasAction
        let bg = NSView(frame: NSRect(origin: .zero, size: rect.size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 0.96).cgColor
        bg.layer?.cornerRadius = 12
        bg.layer?.borderWidth = 0.75
        bg.layer?.borderColor = tint.withAlphaComponent(0.42).cgColor
        let symbol = NSImageView(frame: NSRect(x: 13, y: (height - 24) / 2, width: 24, height: 24))
        symbol.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
        symbol.contentTintColor = tint; symbol.imageScaling = .scaleProportionallyDown
        bg.addSubview(symbol)

        let top = NSTextField(labelWithString: String(receipt.summary.prefix(92)))
        top.font = .systemFont(ofSize: 12.5, weight: .semibold); top.textColor = .white
        top.lineBreakMode = .byTruncatingTail
        top.frame = NSRect(x: 46, y: 36, width: width - (hasAction ? 118 : 59), height: 18)
        bg.addSubview(top)
        let info: String
        if let failure = receipt.steps.first(where: { !$0.success }) {
            info = "\(failure.label)：\(failure.detail) · 菜单栏查看"
        } else {
            info = receipt.steps.last?.detail ?? "菜单栏 · 召唤记录与恢复"
        }
        let second = NSTextField(labelWithString: String(info.prefix(150)))
        second.font = .systemFont(ofSize: 10.5, weight: .medium)
        second.textColor = NSColor(calibratedWhite: 0.77, alpha: 1)
        second.lineBreakMode = .byTruncatingTail
        second.frame = NSRect(x: 46, y: 14, width: width - (hasAction ? 118 : 59), height: 16)
        bg.addSubview(second)
        if let title = actionTitle, hasAction {
            let button = NSButton(title: title, target: self, action: #selector(primaryPressed))
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.frame = NSRect(x: width - 66, y: 20, width: 56, height: 25)
            button.toolTip = title
            bg.addSubview(button)
        }
        bg.setAccessibilityElement(!hasAction)
        bg.setAccessibilityLabel(receipt.shortDescription)
        p.contentView = bg; p.setFrame(rect, display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        let captured = generation
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            p.animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == captured else { return }
            self.panel?.orderOut(nil)
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (receipt.passed ? 4.5 : 7), execute: work)
    }
    @objc private func primaryPressed() {
        let action = primaryAction
        hide()
        action?()
    }
}

/// The only persistent on-desktop control, and only while an explicit
/// temporary stack exists. No app selector, no focus-taking window.
@MainActor
final class SummonStackControl: NSObject {
    private var panel: NSPanel?
    private var label: NSTextField?
    private var previous: NSButton?
    private var next: NSButton?
    private var handler: ((String) -> Void)?
    var isVisible: Bool { panel?.isVisible == true }
    func hide() { panel?.orderOut(nil); handler = nil }
    func show(index: Int, total: Int, screen: NSScreen, action: @escaping (String) -> Void) {
        guard total > 0 else { hide(); return }
        handler = action
        let rect = CGRect(x: screen.visibleFrame.maxX - 179, y: screen.visibleFrame.maxY - 43, width: 167, height: 32)
        let p: NSPanel
        if let panel { p = panel } else {
            p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
            p.level = .floating; p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            let bg = NSView(frame: NSRect(origin: .zero, size: rect.size)); bg.wantsLayer = true
            bg.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 0.95).cgColor
            bg.layer?.cornerRadius = 10; bg.layer?.borderWidth = 0.8
            bg.layer?.borderColor = NSColor.systemPurple.withAlphaComponent(0.48).cgColor
            let text = NSTextField(labelWithString: "")
            text.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
            text.textColor = NSColor.white.withAlphaComponent(0.9)
            text.frame = NSRect(x: 11, y: 8, width: 43, height: 16); bg.addSubview(text); label = text
            func button(_ title: String, _ key: String, x: CGFloat, w: CGFloat, action: Selector) -> NSButton {
                let b = NSButton(title: title, target: self, action: action)
                b.frame = NSRect(x: x, y: 4, width: w, height: 24)
                b.bezelStyle = .rounded; b.controlSize = .small
                b.font = .systemFont(ofSize: 11, weight: .medium)
                b.setAccessibilityLabel(key); b.toolTip = key
                bg.addSubview(b); return b
            }
            previous = button("‹", "上一层窗口", x: 54, w: 29, action: #selector(back))
            next = button("›", "下一层窗口", x: 84, w: 29, action: #selector(forward))
            _ = button("展开", "还原并展开超量窗口", x: 114, w: 46, action: #selector(expand))
            p.contentView = bg; panel = p
            p.setAccessibilityLabel("超量窗口组控制")
        }
        label?.stringValue = "\(index) / \(total)"
        previous?.isEnabled = total > 1; next?.isEnabled = total > 1
        if !p.isVisible { p.setFrame(rect, display: true); p.orderFrontRegardless() }
    }
    @objc private func back() { handler?("xyz.prev") }
    @objc private func forward() { handler?("xyz.next") }
    @objc private func expand() { handler?("xyz.expand") }
}
