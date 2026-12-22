import AppKit
import WebKit
import Carbon
import ApplicationServices

final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
final class SelectionWebView: WKWebView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
}

@MainActor
final class DesktopApp: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    let inventory = DesktopInventory()
    let resources = Bundle.main.resourceURL!.appendingPathComponent("App")
    private let qaReports = CommandLine.arguments.contains { $0.hasPrefix("--qa-") }
    lazy var reportDir: URL = {
        if qaReports {
            return Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("qa/native-validation")
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("dev.summonping.desktop/qa/native-validation")
    }()
    var panel: SelectionPanel!, web: SelectionWebView!, status: NSStatusItem!
    let settings = SettingsStore()
    let loginItem = LoginItemController()
    lazy var clickCues = ClickCueBank(settings: settings)
    lazy var demoAudio = DemoAudioBank(resourceRoot: resources)
    var hotkeys: HotkeyManager?, keyMonitor: Any?, refreshTimer: Timer?
    var settingsWindow: SettingsWindowController?
    var registration: OSStatus { hotkeys?.registrationStatus ?? OSStatus(-1) }
    var ready = false, active = false, session = 0, phase = "idle", selected: [[String: Any]] = []
    private var demoMenu: NSMenuItem!, beginMenu: NSMenuItem!, cancelMenu: NSMenuItem!, versionMenu: NSMenuItem!, soundMenu: NSMenuItem!, clickMenu: NSMenuItem!
    private var resultMenu: NSMenuItem!, recordsMenu: NSMenuItem!, workgroupsMenu: NSMenuItem!, aiMenu: NSMenuItem!, quitMenu: NSMenuItem!
    lazy var actions = DesktopActions(controller: DesktopWindowController())
    private let resultToast = SummonResultToast()
    private let stackControl = SummonStackControl()
    private struct CommittedAction {
        let session: Int
        let type: SummonType
        let targets: [DesktopTarget]
        let screen: NSScreen
        let identities: [String: DesktopWindowSnapshot]
        let closeFallback: DesktopCloseFallback
        let allowedUnrecoverableIDs: Set<String>
        let aiHandoff: Bool
    }
    private var committedAction: CommittedAction?
    private var pendingRejectedReceipt: DesktopActionReceipt?
    private var lastCommittedSession = -1
    private var executingAction = false
    private(set) var actionExecutionCount = 0
    private(set) var lastActionReceipt: DesktopActionReceipt?
    var actionBusy: Bool { executingAction || actions.busy || committedAction != nil || pendingRejectedReceipt != nil }
    // The pre-existing animation-only QA must never execute actual user-window actions.
    private let effectsOnlyQA = CommandLine.arguments.contains("--qa-desktop-walkthrough") || CommandLine.arguments.contains("--qa-settings-live")
    private let actionQA = CommandLine.arguments.contains { $0.hasPrefix("--qa-actions-") }
    private var recordingDemo = false
    private var pendingDemo = false
    private var demoGate = RecordingDemoGate()
    private var demoToken = 0
    private var demoSequence = RecordingDemoSequence()
    private let demoHost = RecordingDemoHost()
    private var demoWatchdog: Task<Void, Never>?
    private var demoStepTask: Task<Void, Never>?
    private var demoStepBusy = false
    private var demoStepGeneration = 0
    private var demoCompleted = false
    private var demoFailed = false
    private var demoError: String?
    private var demoCancelled = false
    private var demoSceneAudio: [[String: Any]] = []
    private var effectsOnly: Bool { effectsOnlyQA || recordingDemo }
    private var knownTargets: [String: DesktopTarget] = [:]
    private var sessionTargets: [String: DesktopTarget] = [:]
    private var knownBackgroundTargets: [String: DesktopTarget] = [:]
    private var knownNewTargets: [String: DesktopTarget] = [:]
    private var knownGraveTargets: [String: DesktopTarget] = [:]
    private var knownUnstartedDock: Set<String> = []
    private var sessionUnstartedDock: Set<String> = []
    private var knownWindowRows: [String: [String: Any]] = [:]
    private var knownWindowChoices: [String: DesktopWindowSnapshot] = [:]
    private var needsLocation: [String: DesktopWindowSnapshot] = [:]
    private var locationTask: Task<Void, Never>?
    private let previews = WindowPreviews()
    private var spaceUpdate: Task<Void, Never>?
    private var lastMissingCheck = Date.distantPast
    private var awaitingAccessibility = false
    private var spaceTransition = false
    private var multiWindowMode: Bool {
        selectionIntent == "summon" && !effectsOnly && selectedType != .normal && selectedType != .revive
    }
    private var selectedWindowIdentities: [String: DesktopWindowSnapshot] = [:]
    private var observedSelectionIDs: Set<String> = []
    private var selectionDetailsKey = ""
    private var selectionDetailsTime = Date.distantPast
    private var previewedFallbackIDs: Set<String> = []
    private var cachedNewRows: [[String: Any]] = []
    private var cachedGraveRows: [[String: Any]] = []
    private var cachedListApps: [String: [String: String]] = [:]
    private var cachedListsTime = Date.distantPast
    private var lastStackRefresh = Date.distantPast
    private var startIntent = "summon"
    private var selectionIntent = "summon"
    private var selectedType: SummonType = .fusion
    var currentScreen: NSScreen?, webSize = CGSize.zero, pendingScreen: NSScreen?, previousApp: NSRunningApplication?
    var lastPointer = CGPoint.zero, lastInteraction = Date(), knownApps = Set<String>()
    var windowCount = 0, dockCount = 0, backgroundAppCount = 0, lastMetrics: [String: Any] = [:]
    var version: String { settings.version.rawValue }
    var muted: Bool { settings.muted }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        panel = SelectionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.hidesOnDeactivate = false; panel.becomesKeyOnlyIfNeeded = false; panel.worksWhenModal = true
        panel.ignoresMouseEvents = true; panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        configureMenu()
        hotkeys = HotkeyManager(onPress: { [weak self] in
            guard let self = self else { return }
            self.save("global-hotkey")
            self.toggle()
        })
        hotkeys?.onRecordingPress = { [weak self] in
            self?.settingsWindow?.retainCurrentShortcut()
            self?.save("hotkey-recording-retained")
        }
        _ = hotkeys?.register(settings.hotkey)
        updateMenu()
        _ = clickCues
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            if self.settingsWindow?.handleRecording(event) == true { return nil }
            // Carbon is the single authority for the registered global chord.
            if self.hotkeys?.matchesRegistered(event) == true { return nil }
            guard self.active else { return event }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "q" { self.menuQuit(); return nil }
            if event.modifierFlags.contains(.control), [123, 124, 125, 126].contains(event.keyCode) { return event }
            if self.spaceTransition && event.keyCode != 53 { return nil }
            self.lastInteraction = Date()
            let key: String
            switch event.keyCode {
            case 53: key = "Escape"
            case 36, 76: key = "Enter"
            case 123: key = "ArrowLeft"
            case 124: key = "ArrowRight"
            case 125: key = "ArrowDown"
            case 126: key = "ArrowUp"
            case 48: key = "Tab"
            case 49: key = " "
            default: key = event.charactersIgnoringModifiers ?? ""
            }
            self.invoke("key", value: key); return nil
        }
        refreshTimer = Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(refreshTimer!, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
        inventory.noteActivation(NSWorkspace.shared.frontmostApplication)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationResignedActive(_:)), name: NSApplication.didResignActiveNotification, object: nil)
        if let screen = NSScreen.main { prepare(screen) }
        save("launched")
        // Normal startup (including a login launch) stays quietly in the menu bar.
        if CommandLine.arguments.contains("--show-settings") { menuSettings() }
        else if CommandLine.arguments.contains("--show-picker") { toggle() }
    }
    func configureMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "召唤师 · DeskSummoner")
        let menu = NSMenu()
        menu.autoenablesItems = false
        @discardableResult func add(_ title: String, _ action: Selector) -> NSMenuItem {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); i.target = self; return i
        }
        demoMenu = add(RecordingDemo.menuTitle, #selector(menuDemo))
        beginMenu = add("开始桌面点选", #selector(menuBegin))
        cancelMenu = add("退出当前演出   Esc", #selector(menuCancel))
        menu.addItem(.separator())
        resultMenu = add("最近召唤：尚无", #selector(menuShowResult))
        resultMenu.isEnabled = false
        recordsMenu = NSMenuItem(title: "召唤记录与恢复", action: nil, keyEquivalent: "")
        menu.addItem(recordsMenu)
        workgroupsMenu = NSMenuItem(title: "近期工作组", action: nil, keyEquivalent: "")
        menu.addItem(workgroupsMenu)
        aiMenu = add("整理选中内容给 AI…", #selector(menuAI))
        menu.addItem(.separator())
        versionMenu = add("", #selector(menuVersion))
        soundMenu = add("全局静音", #selector(menuSound))
        clickMenu = add("点选音效", #selector(menuClickSound))
        menu.addItem(.separator())
        add("设置…", #selector(menuSettings))
        add("授权窗口操作与 Dock 点选…", #selector(menuAccessibility))
        quitMenu = add("退出 DeskSummoner", #selector(menuQuit))
        status.menu = menu
    }
    private func updateActionsMenu() {
        guard let recordsMenu else { return }
        let receipt = lastActionReceipt
        if executingAction {
            resultMenu?.title = "正在执行召唤…"
        } else if let receipt {
            resultMenu?.title = String(receipt.shortDescription.prefix(48))
        } else { resultMenu?.title = "最近召唤：尚无" }
        resultMenu?.isEnabled = receipt != nil && !executingAction && !active
        if let receipt {
            let detail = NSMenu(); detail.autoenablesItems = false
            let header = NSMenuItem(title: "结果：\(receipt.successful)/\(receipt.steps.count) 项成功", action: nil, keyEquivalent: "")
            header.isEnabled = false; detail.addItem(header)
            for step in receipt.steps.prefix(20) {
                let line = NSMenuItem(title: String("\(step.success ? "✓" : "！") \(step.label) · \(step.detail)".prefix(100)), action: nil, keyEquivalent: "")
                line.isEnabled = false; detail.addItem(line)
            }
            if receipt.steps.count > 20 {
                let more = NSMenuItem(title: "其余 \(receipt.steps.count - 20) 项", action: nil, keyEquivalent: "")
                more.isEnabled = false; detail.addItem(more)
            }
            detail.addItem(.separator())
            let show = detail.addItem(withTitle: "重看结果提示", action: #selector(menuShowResult), keyEquivalent: "")
            show.target = self; show.isEnabled = true
            resultMenu?.submenu = detail
        } else { resultMenu?.submenu = nil }
        quitMenu?.isEnabled = !actionBusy
        let groups: [(String, String)] = [
            ("synchro.", "同调 · 工作台"),
            ("xyz.", "超量 · 叠放组"),
            ("grave.", "墓地 · 苏生"),
            ("tribute.", "上级 · 待处理"),
            ("ritual.", "仪式 · 临时清场"),
            ("fusion.", "AI 交接选项")
        ]
        let body = NSMenu(); body.autoenablesItems = false
        let items = actions.menuItems
        func addItem(_ descriptor: DesktopActionMenuItem, to menu: NSMenu) {
            let i = NSMenuItem(title: String(descriptor.label.prefix(90)), action: #selector(menuAction(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = descriptor.identifier
            i.isEnabled = descriptor.enabled && !actionBusy && !active
            menu.addItem(i)
        }
        for (prefix, title) in groups {
            let entries = items.filter { $0.identifier.hasPrefix(prefix) }
            guard !entries.isEmpty else { continue }
            let group = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(); submenu.autoenablesItems = false
            for entry in entries { addItem(entry, to: submenu) }
            group.submenu = submenu; body.addItem(group)
        }
        for entry in items where !entry.identifier.hasPrefix("link.") && !groups.contains(where: { entry.identifier.hasPrefix($0.0) }) {
            addItem(entry, to: body)
        }
        if body.items.isEmpty {
            let empty = NSMenuItem(title: "还没有可恢复的召唤", action: nil, keyEquivalent: "")
            empty.isEnabled = false; body.addItem(empty)
        }
        recordsMenu.submenu = body
        recordsMenu.isEnabled = !actionBusy && !active
        let recent = NSMenu(); recent.autoenablesItems = false
        let linkItems = items.filter { $0.identifier.hasPrefix("link.") }
        for entry in linkItems where entry.identifier.hasPrefix("link.restore.") { addItem(entry, to: recent) }
        let maintenance = linkItems.filter { !$0.identifier.hasPrefix("link.restore.") }
        if !maintenance.isEmpty {
            if !recent.items.isEmpty { recent.addItem(.separator()) }
            let manage = NSMenuItem(title: "工作组操作", action: nil, keyEquivalent: "")
            let submenu = NSMenu(); submenu.autoenablesItems = false
            for entry in maintenance { addItem(entry, to: submenu) }
            manage.submenu = submenu; recent.addItem(manage)
        }
        if recent.items.isEmpty {
            let empty = NSMenuItem(title: "尚未保存工作组", action: nil, keyEquivalent: ""); empty.isEnabled = false; recent.addItem(empty)
        }
        workgroupsMenu?.submenu = recent
        workgroupsMenu?.isEnabled = !actionBusy && !active
        aiMenu?.isEnabled = !actionBusy && !active && pendingScreen == nil
    }
    func updateMenu() {
        let enabled = registration == noErr
        let shortcut = settings.hotkey.displayString
        demoMenu?.isEnabled = !active && pendingScreen == nil && !actionBusy && !recordingDemo
        beginMenu?.title = enabled ? "开始桌面点选   \(shortcut)" : "开始桌面点选   （快捷键不可用）"
        beginMenu?.isEnabled = !active && pendingScreen == nil && !actionBusy && !recordingDemo
        cancelMenu?.isEnabled = active || pendingScreen != nil || recordingDemo
        versionMenu?.title = settings.version == .full ? "切换至精简版（当前：完整版）" : "切换至完整版（当前：精简版）"
        soundMenu?.state = muted ? .on : .off
        clickMenu?.state = settings.clickSoundEnabled ? .on : .off
        status.button?.toolTip = actionBusy && !active ? "召唤师 · DeskSummoner · 正在执行召唤" : "召唤师 · DeskSummoner · \(enabled ? shortcut : "快捷键不可用") · \(settings.version.displayName) · \(muted ? "静音" : "声音开")"
        updateActionsMenu()
    }

    func updateShortcut(_ candidate: HotkeyConfig) -> String? {
        if case .failure(let reason) = HotkeyValidator.validate(candidate) { return reason.localizedDescription }
        guard let manager = hotkeys else { return "全局快捷键暂不可用。" }
        let result = manager.register(candidate)
        guard result == noErr else {
            updateMenu(); save("hotkey-registration-error")
            return "该组合无法注册（\(result)），已保留上一快捷键设置。"
        }
        settings.hotkey = candidate
        updateMenu(); save("hotkey-changed")
        return nil
    }
    func setVersion(_ value: AnimationVersion) {
        settings.version = value; settingsChanged()
    }
    func setMuted(_ value: Bool) {
        settings.muted = value
        if value { clickCues.stopAll() }
        settingsChanged()
    }
    func setClickSoundEnabled(_ value: Bool) {
        settings.clickSoundEnabled = value
        if !value { clickCues.stopAll() }
        settingsChanged()
    }
    func setLoginEnabled(_ enabled: Bool) {
        loginItem.setEnabled(enabled)
        settingsWindow?.refresh()
        save(loginItem.failure == nil ? "login-item-changed" : "login-item-error")
    }
    func settingsChanged() {
        updateMenu(); settingsWindow?.refresh()
        if active {
            invoke("updateSettings", value: ["version": version, "muted": muted, "clickSoundEnabled": settings.clickSoundEnabled])
        }
        if recordingDemo { demoAudio.setMuted(muted) }
        save("settings-changed")
    }
    func applicationDidBecomeActive(_ notification: Notification) { settingsWindow?.refresh() }
    func viewport(_ screen: NSScreen) -> [String: Any] {
        let f = screen.frame, v = screen.visibleFrame
        let safe = CGRect(x: v.minX - f.minX, y: f.maxY - v.maxY, width: v.width, height: v.height)
        func bounds(_ min: CGFloat, _ max: CGFloat, middle: CGFloat) -> [CGFloat] { min <= max ? [min, max] : [middle, middle] }
        let bx = bounds(safe.minX + 300, safe.maxX - 300, middle: safe.midX)
        let by = bounds(safe.minY + 250, safe.maxY - 370, middle: safe.midY - 60)
        return ["width": f.width, "height": f.height, "centreBounds": ["minX": bx[0], "maxX": bx[1], "minY": by[0], "maxY": by[1]]]
    }
    func prepare(_ screen: NSScreen) {
        currentScreen = screen
        guard web == nil || webSize != screen.frame.size else { return }
        ready = false; webSize = screen.frame.size
        let config = WKWebViewConfiguration(), controller = WKUserContentController()
        controller.add(self, name: "desktop")
        let vp = json(viewport(screen))
        let bootstrap = "window.GX_NATIVE_HOST=true;window.SP_VIEWPORT=\(vp);window.addEventListener('error',e=>window.webkit.messageHandlers.desktop.postMessage({action:'error',message:e.message}));window.addEventListener('unhandledrejection',e=>window.webkit.messageHandlers.desktop.postMessage({action:'error',message:String(e.reason?.stack||e.reason)}));"
        controller.addUserScript(WKUserScript(source: bootstrap, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController = controller; config.mediaTypesRequiringUserActionForPlayback = []
        web = SelectionWebView(frame: CGRect(origin: .zero, size: screen.frame.size), configuration: config)
        web.setValue(false, forKey: "drawsBackground"); web.autoresizingMask = [.width, .height]; web.navigationDelegate = self
        panel.contentView = web
        web.loadFileURL(resources.appendingPathComponent("desktop/native/index.html"), allowingReadAccessTo: resources)
    }
    @objc func menuBegin() { toggle() }
    @objc func menuDemo() { startRecordingDemo() }
    @objc private func menuAI() { startSelection(intent: "ai") }
    @objc func menuCancel() { cancel() }
    @objc func menuQuit() { guard !actionBusy else { return }; cancel(); NSApp.terminate(nil) }
    @objc func menuVersion() { setVersion(settings.version == .full ? .quick : .full) }
    @objc func menuSound() { setMuted(!muted) }
    @objc func menuClickSound() { setClickSoundEnabled(!settings.clickSoundEnabled) }
    @objc func menuSettings() {
        guard !actionBusy else { return }
        if active || pendingScreen != nil { cancel() }
        if settingsWindow == nil { settingsWindow = SettingsWindowController(host: self) }
        settingsWindow?.present()
        save("settings-open")
    }
    @objc func menuAccessibility() {
        guard !actionBusy else { return }
        cancel()
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        save("accessibility-requested")
    }
    @objc func spaceChanged() {
        if recordingDemo || pendingDemo { cancel(); return }
        guard active, phase == "selecting" || phase == "picking" else { return }
        guard multiWindowMode, let screen = currentScreen else { cancel(); return }
        // Space transitions briefly expose either desktop, both, or neither.
        // Retain the exact selection, but invalidate the old click regions.
        spaceUpdate?.cancel()
        previews.reset()
        spaceTransition = true
        lastInteraction = Date()
        var empty: [String: Any] = ["session": session, "spaceChanged": true, "transitioning": true,
                                  "intent": selectionIntent, "accessibility": inventory.trusted]
        empty["pointer"] = ["x": lastPointer.x, "y": lastPointer.y]
        invoke("refresh", value: empty)
        let token = session
        spaceUpdate = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard let self, !Task.isCancelled, self.session == token, self.active,
                  self.phase == "selecting" || self.phase == "picking" else { return }
            self.spaceTransition = false
            self.selectionDetailsKey = ""
            self.lastMissingCheck = Date()
            let mouse = NSEvent.mouseLocation
            self.lastPointer = CGPoint(x: mouse.x - screen.frame.minX, y: screen.frame.maxY - mouse.y)
            self.refresh(afterSpaceChange: true)
            self.panel.orderFrontRegardless()
            self.panel.makeKey()
            self.panel.makeFirstResponder(self.web)
            self.sendSelectionDetails()
            self.save("space-resumed")
        }
    }
    @objc func screenChanged() {
        // Hiding the system Dock or menu bar in full screen can change the
        // visible frame without changing the panel's coordinate space.
        if let screen = currentScreen,
           let live = NSScreen.screens.first(where: {
               $0.deviceDescription[.init("NSScreenNumber")] as? NSNumber == screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber
           }), live.frame == screen.frame, live.frame.size == webSize {
            currentScreen = live
            return
        }
        cancel(); webSize = .zero
        if let screen = NSScreen.main { prepare(screen) }
    }
    @objc private func applicationActivated(_ notification: Notification) {
        inventory.noteActivation(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        if recordingDemo { restoreDemoKey() }
    }
    @objc private func applicationResignedActive(_ notification: Notification) {
        if recordingDemo { demoAudio.stop() }
    }
    @objc private func windowBecameKey(_ notification: Notification) {
        guard recordingDemo, let window = notification.object as? NSWindow, window !== panel else { return }
        restoreDemoKey()
    }
    private func restoreDemoKey() {
        guard recordingDemo, active else { return }
        panel.orderFrontRegardless(); panel.makeKey(); panel.makeFirstResponder(web)
    }

    @objc private func menuShowResult() {
        guard !active, let result = lastActionReceipt else { return }
        showResult(result)
    }
    @objc private func menuAction(_ sender: NSMenuItem) {
        guard let identifier = sender.representedObject as? String else { return }
        performMenuAction(identifier)
    }
    private func performMenuAction(_ identifier: String) {
        guard !active, !actionBusy, pendingScreen == nil, !effectsOnly,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        if identifier.hasPrefix("link.rename."),
           let id = UUID(uuidString: String(identifier.dropFirst("link.rename.".count))),
           let scene = actions.sessions.first(where: { $0.id == id }) {
            let alert = NSAlert(); alert.messageText = "重命名工作组"
            alert.informativeText = "只修改工作组的名称，不改变任何窗口。"
            let field = NSTextField(string: scene.name)
            field.frame = NSRect(x: 0, y: 0, width: 250, height: 24)
            alert.accessoryView = field
            alert.addButton(withTitle: "保存"); alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            finishAction(actions.renameScene(id, name: field.stringValue))
            return
        }
        resultToast.hide()
        executingAction = true; updateMenu()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.actions.menuAction(identifier, screen: screen)
            self.finishAction(result)
        }
    }

    func toggle() {
        if recordingDemo || pendingDemo { cancel(); return }
        if active { invoke("hotkey", value: nil); return }
        startSelection(intent: "summon")
    }
    private func startRecordingDemo() {
        guard !actionBusy, !recordingDemo, !pendingDemo else { return }
        if active || pendingScreen != nil { cancel() }
        session += 1
        guard !active, pendingScreen == nil, let token = demoGate.start() else { return }
        resultToast.hide()
        stackControl.hide()
        if settingsWindow?.window?.isVisible == true { settingsWindow?.close() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            demoGate.cancel(); return
        }
        lastPointer = CGPoint(x: mouse.x - screen.frame.minX, y: screen.frame.maxY - mouse.y)
        previousApp = NSWorkspace.shared.frontmostApplication
        recordingDemo = true
        pendingDemo = true
        demoToken = token
        pendingScreen = screen
        prepare(screen)
        updateMenu()
        if ready { beginDemo(screen) }
    }
    func beginDemo(_ screen: NSScreen) {
        guard recordingDemo, pendingDemo, demoGate.alive(demoToken), !actionBusy else {
            pendingScreen = nil; pendingDemo = false; return
        }
        spaceUpdate?.cancel(); spaceTransition = false; previews.reset()
        locationTask?.cancel(); locationTask = nil; needsLocation = [:]
        resultToast.hide(); stackControl.hide()
        pendingScreen = nil; pendingDemo = false; session += 1
        selected = []; selectedType = .fusion; lastMetrics = [:]; demoSceneAudio = []
        currentScreen = screen
        do { try demoHost.start(on: screen) } catch {
            cancel(); save("recording-demo-error", extra: ["message": error.localizedDescription]); return
        }
        do { try demoAudio.warmup(); demoAudio.setMuted(muted) } catch {
            cancel(); save("recording-demo-error", extra: ["message": error.localizedDescription]); return
        }
        demoCompleted = false
        demoFailed = false
        demoError = nil
        demoCancelled = false
        demoStepTask?.cancel(); demoStepTask = nil
        demoStepGeneration += 1
        demoSequence.begin(session: session)
        demoWatchdog?.cancel()
        demoWatchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(RecordingDemo.watchdog * 1_000_000_000))
            guard let self, !Task.isCancelled, self.recordingDemo else { return }
            self.cancel()
        }
        let frame = screen.frame, visible = screen.visibleFrame
        let data: [String: Any] = [
            "session": session,
            "demo": true,
            "effectsOnly": true,
            "intent": "demo",
            "windows": [],
            "dock": [],
            "apps": [:],
            "pointer": ["x": lastPointer.x, "y": lastPointer.y],
            "version": version,
            "muted": muted,
            "clickSoundEnabled": settings.clickSoundEnabled,
            "reduced": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "introMs": Int(RecordingDemo.introDelay * 1000),
            "safe": [
                "x": visible.minX - frame.minX,
                "y": frame.maxY - visible.maxY,
                "w": visible.width,
                "h": visible.height
            ]
        ]
        panel.setFrame(screen.frame, display: true); panel.ignoresMouseEvents = false
        active = true; phase = "playing"; updateMenu()
        panel.orderFrontRegardless(); panel.makeKey(); panel.makeFirstResponder(web)
        invoke("beginDemo", value: data)
        save("recording-demo-open")
    }
    private func startSelection(intent: String) {
        guard !actionBusy, !recordingDemo, !pendingDemo else { return }
        if pendingScreen != nil { cancel(); return }
        guard !active else { return }
        resultToast.hide()
        stackControl.hide()
        if settingsWindow?.window?.isVisible == true { settingsWindow?.close() }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        lastPointer = CGPoint(x: mouse.x - screen.frame.minX, y: screen.frame.maxY - mouse.y)
        previousApp = NSWorkspace.shared.frontmostApplication
        inventory.noteActivation(previousApp)
        startIntent = intent
        pendingScreen = screen; prepare(screen)
        updateMenu()
        if ready { begin(screen) }
    }
    func begin(_ screen: NSScreen) {
        guard !actionBusy, !recordingDemo, !pendingDemo else { pendingScreen = nil; pendingDemo = false; return }
        spaceUpdate?.cancel(); spaceTransition = false; previews.reset()
        locationTask?.cancel(); locationTask = nil; needsLocation = [:]
        resultToast.hide(); stackControl.hide()
        pendingScreen = nil; session += 1; selected = []; selectedType = .fusion; lastMetrics = [:]; knownApps = []
        knownTargets = [:]; sessionTargets = [:]; knownBackgroundTargets = [:]; knownNewTargets = [:]; knownGraveTargets = [:]
        knownUnstartedDock = []; sessionUnstartedDock = []
        knownWindowRows = [:]; knownWindowChoices = [:]; selectionDetailsKey = ""; selectionDetailsTime = .distantPast
        previewedFallbackIDs = []
        selectedWindowIdentities = [:]; observedSelectionIDs = []
        cachedNewRows = []; cachedGraveRows = []; cachedListApps = [:]; cachedListsTime = .distantPast
        selectionIntent = startIntent; startIntent = "summon"; lastInteraction = Date()
        var data = inventory.snapshot(screen: screen, session: session, excludingForeground: previousApp)
        updateKnownTargets(data)
        enrichSelectionData(&data, includeLists: true)
        windowCount = (data["windows"] as? [[String: Any]])?.count ?? 0; dockCount = (data["dock"] as? [[String: Any]])?.count ?? 0
        knownApps = Set((data["apps"] as? [String: Any] ?? [:]).keys)
        data["pointer"] = ["x": lastPointer.x, "y": lastPointer.y]; data["version"] = version; data["muted"] = muted
        data["clickSoundEnabled"] = settings.clickSoundEnabled
        data["hotkey"] = settings.hotkey.displayString
        data["reduced"] = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        data["effectsOnly"] = effectsOnly
        data["intent"] = selectionIntent
        panel.setFrame(screen.frame, display: true); panel.ignoresMouseEvents = false
        active = true; phase = "picking"; updateMenu()
        panel.orderFrontRegardless(); panel.makeKey(); panel.makeFirstResponder(web)
        invoke("begin", value: data)
        save("selection-open")
    }
    func refresh(afterSpaceChange: Bool = false) {
        if awaitingAccessibility && inventory.trusted {
            updateMenu()
            save("accessibility-restored")
        }
        if settingsWindow?.window?.isVisible == true { settingsWindow?.refreshLoginStatus() }
        if !active && !actionBusy && !effectsOnly && !actionQA, let result = actions.reconcilePendingClosures() {
            lastActionReceipt = result; updateMenu(); showResult(result)
            save("pending-close-updated", extra: ["action_operation": result.operation,
                                                  "action_passed": result.passed, "action_successful_steps": result.successful])
        }
        if !active && !actionBusy && !effectsOnly && !actionQA && stackControl.isVisible &&
            Date().timeIntervalSince(lastStackRefresh) > 2 { updateStackControl() }
        if recordingDemo { return }
        guard active, !spaceTransition, ["picking", "selecting"].contains(phase), let screen = currentScreen else { return }
        if Date().timeIntervalSince(lastInteraction) > 90 { cancel(); return }
        // Keep the "background" definition anchored to the foreground that
        // existed before this non-activating overlay was presented.
        var data = inventory.snapshot(screen: screen, session: session, excludingForeground: previousApp)
        updateKnownTargets(data)
        enrichSelectionData(&data, includeLists: (selectedType == .normal || selectedType == .revive) && Date().timeIntervalSince(cachedListsTime) > 2.0)
        windowCount = (data["windows"] as? [[String: Any]])?.count ?? 0; dockCount = (data["dock"] as? [[String: Any]])?.count ?? 0
        let apps = data["apps"] as? [String: Any] ?? [:]
        data["apps"] = apps.filter { !knownApps.contains($0.key) }; knownApps.formUnion(apps.keys)
        data["effectsOnly"] = effectsOnly
        data["intent"] = selectionIntent
        if afterSpaceChange {
            data["spaceChanged"] = true
            data["pointer"] = ["x": lastPointer.x, "y": lastPointer.y]
        }
        if multiWindowMode, !selectedWindowIdentities.isEmpty, Date().timeIntervalSince(lastMissingCheck) > 1.4 {
            lastMissingCheck = Date()
            // Invisibility, minimization and an AX timeout are not evidence of
            // closure. Only the original process/window can retire a selection.
            data["removedWindowIDs"] = selectedWindowIdentities.compactMap { id, old -> String? in
                guard knownWindowRows[id] == nil, actions.controller.definitelyGone(old) else { return nil }
                return id
            }
        }
        invoke("refresh", value: data)
    }
    private func updateKnownTargets(_ data: [String: Any]) {
        var targets: [String: DesktopTarget] = [:]
        let windows = data["windows"] as? [[String: Any]] ?? []
        let dock = data["dock"] as? [[String: Any]] ?? []
        knownWindowRows = [:]; knownUnstartedDock = []
        for row in windows + dock {
            if let t = DesktopTarget(payload: row) {
                targets[t.id] = t
                if t.kind == .win { knownWindowRows[t.id] = row }
                if t.kind == .dock, row["running"] as? Bool == false { knownUnstartedDock.insert(t.id) }
                if t.kind == .dock, let raw = row["appURL"] as? String, let url = URL(string: raw) {
                    actions.controller.rememberApplicationURL(t.app, url)
                }
            }
        }
        knownTargets = targets
        sessionTargets.merge(targets) { _, latest in latest }
        sessionUnstartedDock.formUnion(knownUnstartedDock)
        var background: [String: DesktopTarget] = [:]
        for row in data["backgroundApps"] as? [[String: Any]] ?? [] {
            guard let target = DesktopTarget(payload: row), target.kind == .dock else { continue }
            background[target.id] = target
            if let raw = row["appURL"] as? String, let url = URL(string: raw) {
                actions.controller.rememberApplicationURL(target.app, url)
            }
        }
        if let row = data["foregroundApp"] as? [String: Any], let t = DesktopTarget(payload: row),
           let raw = row["appURL"] as? String, let url = URL(string: raw) {
            actions.controller.rememberApplicationURL(t.app, url)
        }
        knownBackgroundTargets = background
        backgroundAppCount = background.count
    }
    private func targetPayload(_ target: DesktopTarget) -> [String: Any] {
        ["id": target.id, "kind": target.kind.rawValue, "app": target.app, "key": target.id]
    }
    private func sameSelectedIdentity(_ old: DesktopWindowSnapshot, _ now: DesktopWindowSnapshot) -> Bool {
        old.id != nil && old.id == now.id && old.app == now.app && old.pid == now.pid &&
        old.launchDate != nil && old.launchDate == now.launchDate &&
        old.documentURL == now.documentURL && old.title == now.title
    }
    private func dockRepresentsWindow(_ type: SummonType) -> Bool {
        switch type { case .synchro, .xyz, .link, .ritual: return true; default: return false }
    }
    private func captureSelectionIdentities() {
        guard !effectsOnly, active, phase == "selecting" else { return }
        let windows = selected.compactMap(DesktopTarget.init(payload:)).filter {
            $0.kind == .win || ($0.kind == .dock && dockRepresentsWindow(selectedType))
        }
        let ids = Set(windows.map(\.id))
        selectedWindowIdentities = selectedWindowIdentities.filter { ids.contains($0.key) }
        observedSelectionIDs.formIntersection(ids)
        for t in windows where observedSelectionIDs.insert(t.id).inserted {
            let listed = knownWindowChoices[t.id]
            guard sessionTargets[t.id] == t || listed?.target == t,
                  let current = actions.controller.snapshot(for: t), current.id != nil else { continue }
            if sessionTargets[t.id] == nil, let listed, !sameSelectedIdentity(listed, current) { continue }
            selectedWindowIdentities[t.id] = current
        }
    }
    private func enrichSelectionData(_ data: inout [String: Any], includeLists: Bool) {
        if includeLists {
            cachedListsTime = Date()
            cachedNewRows = []; cachedGraveRows = []; cachedListApps = [:]
            knownNewTargets = [:]; knownGraveTargets = [:]
            var appRows = data["backgroundApps"] as? [[String: Any]] ?? []
            if let front = data["foregroundApp"] as? [String: Any] { appRows.insert(front, at: 0) }
            let frontKey = (data["foregroundApp"] as? [String: Any])?["app"] as? String
            for row in appRows {
                guard let app = row["app"] as? String, actions.controller.allows(app),
                      actions.controller.canOpenNewWindow(app) else { continue }
                let target = DesktopTarget.newWindow(app)
                knownNewTargets[target.id] = target
                var item = targetPayload(target)
                item["foreground"] = app == frontKey
                item["title"] = row["title"] as? String ?? actions.controller.name(app)
                cachedNewRows.append(item)
            }
            if !effectsOnlyQA {
                let dates = RelativeDateTimeFormatter()
                dates.unitsStyle = .short
                dates.locale = Locale(identifier: "zh_CN")
                for entry in actions.graveyard.prefix(100) where actions.controller.allows(entry.window.app) {
                    let app = entry.window.app
                    let target = DesktopTarget.grave(entry.id, app: app)
                    if let raw = entry.window.appURL, let url = URL(string: raw) {
                        actions.controller.rememberApplicationURL(app, url)
                    }
                    cachedListApps[app] = inventory.appMetadata(app, name: entry.window.appName, appURL: entry.window.appURL)
                    let positioned = entry.restored.flatMap { actions.controller.current($0) } != nil
                    let recoverable = positioned || actions.controller.recoveryAvailable(entry.window)
                    let launchable = actions.controller.applicationURL(app) != nil
                    let status = positioned ? "position" : recoverable ? "recoverable" : launchable ? "appOnly" : "unavailable"
                    var row = targetPayload(target)
                    row["title"] = entry.window.title.isEmpty ? entry.window.appName : entry.window.title
                    row["detail"] = positioned ? "已打开 · 可补原布局" : recoverable ? "可恢复原窗口" : launchable ? "原入口失效 · 仅打开应用" : "恢复入口已失效"
                    row["status"] = status
                    row["dateLabel"] = dates.localizedString(for: entry.date, relativeTo: Date())
                    if recoverable { knownGraveTargets[target.id] = target }
                    if launchable && !recoverable {
                        let open = DesktopTarget.graveApp(entry.id, app: app)
                        knownGraveTargets[open.id] = open
                        row["openAppTarget"] = targetPayload(open)
                    }
                    cachedGraveRows.append(row)
                }
            }
        }
        var apps = data["apps"] as? [String: [String: String]] ?? [:]
        apps.merge(cachedListApps) { current, _ in current }
        data["apps"] = apps
        data["newWindowApps"] = cachedNewRows
        data["graveEntries"] = cachedGraveRows
    }

    private func rowForWindow(_ window: DesktopWindowSnapshot, includeRisk: Bool = false) -> [String: Any] {
        let target = window.target
        var row = knownWindowRows[target.id] ?? targetPayload(target)
        row["title"] = window.title.isEmpty ? window.appName : window.title
        row["minimized"] = window.minimized
        row["hidden"] = NSRunningApplication(processIdentifier: window.pid)?.isHidden == true
        row["visibleOnDesktop"] = knownWindowRows[target.id] != nil
        if includeRisk { row["risk"] = actions.controller.closeCapability(window).rawValue }
        return row
    }
    private func requestWindowList(_ data: [String: Any]) {
        guard active, phase == "selecting", !spaceTransition, multiWindowMode,
              data["session"] as? Int == session,
              (data["type"] as? String ?? selectedType.rawValue) == selectedType.rawValue else { return }
        let app = data["app"] as? String
        let request = data["request"] as? Int ?? 0
        if let app {
            guard knownTargets["dock:\(app)"] != nil || knownWindowRows.values.contains(where: { $0["app"] as? String == app })
                || previousApp?.bundleIdentifier == app else { return }
        } else if selectedType != .tribute { return }
        previews.reset()
        lastInteraction = Date()
        let keys: [String]
        if let app { keys = [app] }
        else {
            keys = Set(NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
            }.map { $0.bundleIdentifier ?? "pid:\($0.processIdentifier)" }).sorted()
        }
        let onScreen = Set((CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []).compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
        var rows: [[String: Any]] = [], apps: [String: [String: String]] = [:]
        var previewWindows: [DesktopWindowSnapshot] = []
        for key in keys where actions.controller.allows(key) {
            for window in actions.controller.windows(for: key) where window.id != nil {
                let t = window.target
                if app == nil && knownWindowRows[t.id] != nil { continue }
                knownWindowChoices[t.id] = window
                apps[key] = inventory.appMetadata(key, name: window.appName, appURL: window.appURL)
                var row = rowForWindow(window, includeRisk: selectedType == .tribute && app != nil)
                if app != nil {
                    row["fullScreen"] = actions.controller.listedFullScreen(window)
                    row["onScreen"] = window.id.map { onScreen.contains($0) } ?? false
                    previewWindows.append(window)
                }
                rows.append(row)
                if app == nil && rows.count >= 120 { break }
            }
            if rows.count >= 120 { break }
        }
        knownApps.formUnion(apps.keys)
        if let app {
            let pending = actions.controller.otherSpaceChoices(for: app, excluding: Set(previewWindows.compactMap(\.id)))
            for window in pending {
                let id = window.target.id
                guard !rows.contains(where: { $0["id"] as? String == id }) else { continue }
                // An open strip may refresh while a window is selected. Never
                // rebind a pending selection to a new title or app incarnation.
                if selectedWindowIdentities[id] == nil &&
                    (!observedSelectionIDs.contains(id) || needsLocation[id] == nil) {
                    needsLocation[id] = window
                }
                var row = targetPayload(window.target)
                row["title"] = window.title
                row["onScreen"] = false
                row["needsLocation"] = true
                row["visibleOnDesktop"] = false
                rows.append(row)
            }
            previews.open(.init(session: session, type: selectedType, app: app, number: request),
                          windows: previewWindows + pending, pending: Set(pending.map { $0.target.id }))
        }
        let result: [String: Any] = ["session": session, "app": app as Any? ?? NSNull(), "rows": rows, "apps": apps,
             "type": selectedType.rawValue, "request": request, "previewAccess": app == nil ? "unsupported" : WindowPreviews.access,
             "detail": rows.isEmpty ? (inventory.trusted ? "没有能唯一确认的窗口，请切到对应桌面直接点选" : "请先授权辅助功能") : ""]
        invoke("windowChoices", value: result)
    }

    private func requestPreviews(_ data: [String: Any]) {
        guard active, phase == "selecting", !spaceTransition, multiWindowMode,
              let token = previews.request, token.session == session, token.type == selectedType,
              data["session"] as? Int == session, data["type"] as? String == token.type.rawValue,
              data["request"] as? Int == token.number, data["app"] as? String == token.app,
              let ids = data["ids"] as? [String] else { return }
        previews.enqueue(ids, for: token, controller: actions.controller) { [weak self] id, image in
            guard let self, self.active, self.phase == "selecting", self.previews.request == token else { return }
            self.invoke("windowPreview", value: ["session": token.session, "type": token.type.rawValue,
                       "app": token.app, "request": token.number, "id": id, "image": image])
        }
    }

    // No app activation while browsing. After Enter, resolve only previously
    // unseen, individually selected Window-menu entries, then rerun the same
    // safety preflight as a direct click. Never execute from a CG label.
    private func locateChoices(_ data: [String: Any]) {
        guard active, phase == "selecting", !spaceTransition, multiWindowMode, locationTask == nil,
              data["session"] as? Int == session, data["type"] as? String == selectedType.rawValue,
              let ids = data["ids"] as? [String], !ids.isEmpty, Set(ids).count == ids.count,
              selected.compactMap({ $0["id"] as? String }) == ids else { return }
        let token = session, kind = selectedType
        lastInteraction = Date()
        locationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            @MainActor func sameChoice() -> Bool {
                !Task.isCancelled && self.session == token && self.active && self.phase == "selecting" &&
                    self.selectedType == kind && self.selected.compactMap { $0["id"] as? String } == ids
            }
            var success = true
            for id in ids where self.selectedWindowIdentities[id] == nil {
                guard sameChoice(), let window = self.needsLocation[id],
                      let actual = await self.actions.controller.locateOtherSpace(window), sameChoice(),
                      actual.target == window.target else { success = false; break }
                self.knownWindowChoices[id] = actual
                self.selectedWindowIdentities[id] = actual
                self.needsLocation.removeValue(forKey:id)
            }
            try? await Task.sleep(nanoseconds: 380_000_000)
            for _ in 0..<20 where self.spaceTransition && sameChoice() {
                try? await Task.sleep(nanoseconds: 70_000_000)
            }
            guard sameChoice() else { return }
            self.locationTask = nil
            self.selectionDetailsKey = ""
            self.sendSelectionDetails(located: success && !self.spaceTransition)
        }
    }

    private func requestPreviewAccess(_ data: [String: Any]) {
        guard active, phase == "selecting", multiWindowMode, data["session"] as? Int == session,
              previews.request?.session == session, WindowPreviews.access == "off" else { return }
        // A non-activating panel must never sit on top of the TCC sheet.
        cancel()
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Action-specific preflight is for the cursor hint only. The commit
    /// and execution paths revalidate all window identities and the native capability.
    private func sendSelectionDetails(located: Bool? = nil) {
        guard active, phase == "selecting", !effectsOnly, locationTask == nil,
              located != nil || selectedType == .tribute || (selectedType == .fusion && selectionIntent == "summon")
                  || [.synchro, .xyz, .link].contains(selectedType) else { return }
        let targets = selected.compactMap(DesktopTarget.init(payload:))
        let key = selectedType.rawValue + ":" + targets.map { "\($0.kind.rawValue)/\($0.id)/\($0.app)" }.joined(separator: "|")
        guard key != selectionDetailsKey else { return }
        selectionDetailsKey = key; selectionDetailsTime = Date()
        if selectedType == .tribute { previewedFallbackIDs = [] }
        let currentSession = session, currentType = selectedType
        Task { @MainActor [weak self] in
            guard let self, self.active, self.session == currentSession, self.phase == "selecting",
                  self.selectedType == currentType, self.selectionDetailsKey == key else { return }
            var result: [String: Any] = ["session": currentSession, "selected": targets.map(self.targetPayload)]
            if let located { result["located"] = located }
            if [.synchro, .xyz, .link].contains(currentType) {
                result["fullScreenCount"] = targets.compactMap { self.selectedWindowIdentities[$0.id] }
                    .filter { self.actions.controller.listedFullScreen($0) }.count
            }
            if currentType == .tribute {
                var risks: [String: [String: String]] = [:]
                var fallbackIDs = Set<String>()
                for t in targets {
                    let current = self.actions.controller.snapshot(for: t)
                    let status: DesktopCloseCapability
                    if let now = current, let original = self.selectedWindowIdentities[t.id],
                       self.sameSelectedIdentity(original, now) {
                        status = self.actions.controller.closeCapability(now)
                    } else { status = .blocked }
                    let message: String
                    switch status {
                    case .recoverable: message = "有可靠恢复入口，正常关闭"
                    case .fallback: message = "没有可靠恢复入口；默认只收起"
                    case .blocked: message = "无法安全确认此窗口，未关闭"
                    }
                    if status == .fallback { fallbackIDs.insert(t.id) }
                    risks[t.id] = ["status": status.rawValue, "detail": message]
                }
                self.previewedFallbackIDs = fallbackIDs
                result["closeRisks"] = risks
            } else if currentType == .fusion && !targets.isEmpty {
                let exact = targets.filter { $0.kind == .win }.allSatisfy { t in
                    guard let old = self.selectedWindowIdentities[t.id],
                          let now = self.actions.controller.snapshot(for: t) else { return false }
                    return self.sameSelectedIdentity(old, now)
                }
                let check = exact ? self.actions.controller.selectionMergePreview(targets) :
                    (preview: DesktopMergePreview(status: .blocked, detail: "原窗口身份已变化；请重新点选。", scope: []), prepareCount: 0)
                let preview = check.preview
                var apps: [String: [String: String]] = [:]
                let rows = preview.scope.map { w -> [String: Any] in
                    let t = w.target
                    self.knownWindowChoices[t.id] = w
                    apps[w.app] = self.inventory.appMetadata(w.app, name: w.appName, appURL: w.appURL)
                    return self.rowForWindow(w)
                }
                self.knownApps.formUnion(apps.keys)
                result["apps"] = apps
                result["fusion"] = ["status": preview.status.rawValue, "detail": preview.detail, "scopeCount": rows.count,
                                    "scope": rows, "prepareCount": check.prepareCount]
            }
            self.invoke("selectionDetails", value: result)
        }
    }
    private func commit(_ data: [String: Any]) {
        guard !effectsOnly, active, phase == "selecting", !actionBusy, !recordingDemo,
              data["session"] as? Int == session, session != lastCommittedSession,
              let raw = data["type"] as? String, let type = SummonType(rawValue: raw), type == selectedType,
              let rows = data["selected"] as? [[String: Any]], !rows.isEmpty,
              let screen = currentScreen else { return }
        let targets = rows.compactMap(DesktopTarget.init(payload:))
        let ai = selectionIntent == "ai"
        let closeFallback = (data["closeFallback"] as? String).flatMap(DesktopCloseFallback.init(rawValue:)) ?? .minimize
        let allowedSelection: Bool
        switch type {
        case .normal:
            allowedSelection = targets.count == 1 && targets.allSatisfy { t in
                (t.kind == .dock && (knownBackgroundTargets[t.id] == t ||
                    (sessionTargets[t.id] == t && sessionUnstartedDock.contains(t.id)))) ||
                (t.kind == .newWindow && knownNewTargets[t.id] == t)
            }
        case .revive:
            allowedSelection = targets.count == 1 && targets.allSatisfy { knownGraveTargets[$0.id] == $0 }
        case .tribute:
            allowedSelection = targets.allSatisfy { t in t.kind == .win &&
                (sessionTargets[t.id] == t || knownWindowChoices[t.id]?.target == t) && selectedWindowIdentities[t.id] != nil }
        case .fusion:
            if ai { allowedSelection = targets.allSatisfy { sessionTargets[$0.id] == $0 } }
            else {
                allowedSelection = targets.allSatisfy { t in t.kind == .win &&
                    (sessionTargets[t.id] == t || knownWindowChoices[t.id]?.target == t) && selectedWindowIdentities[t.id] != nil }
                    && actions.controller.selectionMergePreview(targets).preview.status == .ready
            }
        default:
            allowedSelection = targets.allSatisfy { t in
                (sessionTargets[t.id] == t || (t.kind == .win && knownWindowChoices[t.id]?.target == t)) &&
                (t.kind == .win || t.kind == .dock) && selectedWindowIdentities[t.id] != nil
            }
        }
        // A local page can commit only the actual ordered selection from live
        // inventory. Stale and hand-written/unknown identities never execute.
        guard targets.count == rows.count, targets == selected.compactMap(DesktopTarget.init(payload:)),
              Set(targets.map(\.id)).count == targets.count,
              allowedSelection, !spaceTransition, (!ai || type == .fusion),
              (data["intent"] as? String ?? "summon") == selectionIntent,
              targets.allSatisfy({ actions.controller.allows($0.app) }) else {
            lastCommittedSession = session
            pendingRejectedReceipt = DesktopActionReceipt(operation: type.rawValue, summary: "选中的目标已变化", steps: [DesktopActionStep("桌面目标", false, "请重新点选")])
            return
        }
        var identities: [String: DesktopWindowSnapshot] = [:]
        var allowedUnrecoverableIDs = Set<String>()
        var executionTargets: [DesktopTarget] = []
        // Freeze exact selected window identities before the animation for all
        // real writes. A window disappearing/reused while the effects play
        // must never turn into another window or a launch.
        for t in targets {
            let actualWindow = t.kind == .win || (t.kind == .dock && dockRepresentsWindow(type))
            if !actualWindow { executionTargets.append(t); continue }
            guard let selectedIdentity = selectedWindowIdentities[t.id],
                  let w = actions.controller.current(selectedIdentity),
                  let originalID = w.id, (t.kind != .win || originalID == t.windowID),
                  sameSelectedIdentity(selectedIdentity, w) else {
                lastCommittedSession = session
                pendingRejectedReceipt = DesktopActionReceipt(operation: type.rawValue, summary: "窗口无法唯一确认",
                    steps: [DesktopActionStep(actions.controller.name(t.app), false, "所选窗口已变化；未执行")])
                return
            }
            if let old = knownWindowChoices[t.id], knownWindowRows[t.id] == nil,
               (old.pid != w.pid || old.launchDate != w.launchDate || old.title != w.title || old.documentURL != w.documentURL) {
                lastCommittedSession = session
                pendingRejectedReceipt = DesktopActionReceipt(operation: type.rawValue, summary: "窗口列表已变化",
                    steps: [DesktopActionStep(actions.controller.name(t.app), false, "请重新选择具体窗口")])
                return
            }
            let concrete = w.target
            executionTargets.append(concrete)
            identities[concrete.id] = w
            if type == .tribute, closeFallback == .close, previewedFallbackIDs.contains(t.id),
               actions.controller.closeCapability(w) == .fallback {
                allowedUnrecoverableIDs.insert(t.id)
            }
        }
        guard Set(executionTargets.map(\.id)).count == executionTargets.count else {
            lastCommittedSession = session
            pendingRejectedReceipt = DesktopActionReceipt(operation: type.rawValue, summary: "同一窗口重复选中",
                steps: [DesktopActionStep("窗口", false, "请重新点选不同窗口")])
            return
        }
        lastCommittedSession = session
        committedAction = CommittedAction(session: session, type: type, targets: executionTargets, screen: screen,
                                          identities: identities, closeFallback: closeFallback,
                                          allowedUnrecoverableIDs: allowedUnrecoverableIDs, aiHandoff: ai)
        updateMenu()
        save("action-committed", extra: ["action_type":raw])
    }
    private func performCommittedActionIfNeeded() {
        if let rejected = pendingRejectedReceipt, !active, !executingAction {
            pendingRejectedReceipt = nil; finishAction(rejected); return
        }
        guard let job = committedAction, !active, !executingAction else { return }
        committedAction = nil; executingAction = true; updateMenu()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let screen = NSScreen.screens.first(where: { $0.frame == job.screen.frame }) ?? NSScreen.main ?? job.screen
            let result = await self.actions.execute(job.type, targets: job.targets, screen: screen,
                                                    closeFallback: job.closeFallback, expected: job.identities, aiHandoff: job.aiHandoff,
                                                    allowedUnrecoverableIDs: job.allowedUnrecoverableIDs)
            self.finishAction(result)
        }
    }
    private func finishAction(_ result: DesktopActionReceipt) {
        executingAction = false; lastActionReceipt = result; actionExecutionCount += 1
        updateMenu(); showResult(result); updateStackControl()
        // Production runtime diagnostics keep counts only, never fusion body or
        // human document names/URLs from the action receipt.
        save("action-complete", extra: ["action_operation":result.operation, "action_passed":result.passed,
            "action_successful_steps":result.successful, "action_total_steps":result.steps.count])
    }
    private func showResult(_ result: DesktopActionReceipt) {
        let available = Set(actions.menuItems.filter(\.enabled).map(\.identifier))
        let action: (String, String)?
        switch result.operation {
        case "synchro" where available.contains("synchro.restore"): action = ("还原", "synchro.restore")
        case "ritual" where available.contains("ritual.restore"): action = ("还原", "ritual.restore")
        case let op where op.hasPrefix("tribute") && actions.latestClosedCount > 0 && available.contains("tribute.reviveBatch"):
            action = ("恢复", "tribute.reviveBatch")
        case "link":
            if let id = actions.sessions.first?.id, available.contains("link.restore.\(id.uuidString)") {
                action = ("恢复", "link.restore.\(id.uuidString)")
            } else { action = nil }
        default: action = nil
        }
        if let action {
            resultToast.show(result, actionTitle: action.0) { [weak self] in self?.performMenuAction(action.1) }
        } else { resultToast.show(result) }
    }
    private func updateStackControl() {
        lastStackRefresh = Date()
        guard !effectsOnly, !actionQA, !active, !actionBusy,
              let group = actions.stackControlInfo,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            stackControl.hide(); return
        }
        stackControl.show(index: group.index, total: group.total, screen: screen) { [weak self] command in
            self?.performMenuAction(command)
        }
    }
    func cancel() {
        let demoWasActive = recordingDemo || pendingDemo || demoHost.active
        pendingScreen = nil
        pendingDemo = false
        startIntent = "summon"
        stopDemoWork()
        if recordingDemo { demoGate.cancel(); recordingDemo = false }
        if demoWasActive {
            demoCancelled = true
            clickCues.stopAll()
            demoAudio.stop()
            demoHost.cleanup()
            writeDemoReport(finished: false, cancelled: true, error: nil)
        }
        if active { invoke("cancel", value: nil) }
        hide(); save("cancelled")
    }
    private func stopDemoWork() {
        demoStepGeneration += 1
        demoStepTask?.cancel(); demoStepTask = nil
        demoSequence.cancel(); demoWatchdog?.cancel(); demoWatchdog = nil; demoStepBusy = false
    }
    private func demoStepStillCurrent(session stepSession: Int, token: Int, generation: Int) -> Bool {
        !Task.isCancelled && recordingDemo && demoGate.alive(token) && session == stepSession && demoStepGeneration == generation
    }
    func hide() {
        spaceUpdate?.cancel(); spaceUpdate = nil; spaceTransition = false
        locationTask?.cancel(); locationTask = nil; needsLocation.removeAll()
        previews.reset()
        pendingDemo = false
        stopDemoWork()
        let demoEnding = recordingDemo
        if demoEnding { clickCues.stopAll(); demoAudio.stop() }
        if demoHost.active { demoHost.cleanup() }
        if recordingDemo { demoGate.finish(demoToken); recordingDemo = false }
        if demoEnding {
            switch RecordingDemo.hideDisposition(completed: demoCompleted, failed: demoFailed, alreadyCancelled: demoCancelled) {
            case .finished:
                writeDemoReport(finished: true, cancelled: false, error: nil)
            case .cancelled:
                demoCancelled = true
                writeDemoReport(finished: false, cancelled: true, error: nil)
            case .failed:
                writeDemoReport(finished: false, cancelled: false, error: demoError)
            case .preserve:
                break
            }
        }
        active = false; phase = "idle"; panel.ignoresMouseEvents = true; panel.orderOut(nil); updateMenu()
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousApp?.activate(options: [.activateIgnoringOtherApps])
        }
        performCommittedActionIfNeeded()
        if !actionBusy { updateStackControl() }
    }
    func invoke(_ method: String, value: Any?) {
        guard web != nil else { return }
        web.evaluateJavaScript("window.SPDesktop?.\(method)(\(value.map(json) ?? ""));void 0") { [weak self] _, error in
            if let error = error { self?.hide(); self?.save("javascript-error", extra: ["message": error.localizedDescription]) }
        }
    }
    private func handleDemoStep(_ data: [String: Any], kind: String) {
        guard recordingDemo, active, !demoStepBusy,
              let step = data["step"] as? Int, let scene = data["scene"] as? String,
              data["session"] as? Int == session,
              demoSequence.accept(session: session, step: step, kind: kind, scene: scene) else { return }
        demoStepBusy = true
        let token = demoToken
        let stepSession = session
        demoStepGeneration += 1
        let generation = demoStepGeneration
        demoStepTask?.cancel()
        demoStepTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.demoStepGeneration == generation {
                    self.demoStepBusy = false
                    self.demoStepTask = nil
                }
            }
            guard self.demoStepStillCurrent(session: stepSession, token: token, generation: generation) else { return }
            do {
                let payload: [String: Any]
                if kind == "prepare" { payload = try await self.demoHost.prepare(scene: scene) }
                else { payload = try await self.demoHost.execute(scene: scene) }
                guard self.demoStepStillCurrent(session: stepSession, token: token, generation: generation) else { return }
                var reply = payload
                reply["session"] = stepSession
                reply["step"] = step
                reply["scene"] = scene
                reply["ok"] = true
                self.invoke(kind == "prepare" ? "demoPrepared" : "demoResult", value: reply)
                self.restoreDemoKey()
                self.writeDemoReport(finished: false, cancelled: false, error: nil)
            } catch is CancellationError {
                return
            } catch {
                guard self.demoStepStillCurrent(session: stepSession, token: token, generation: generation) else { return }
                self.demoFailed = true
                self.demoError = error.localizedDescription
                let reply: [String: Any] = ["session": stepSession, "step": step, "scene": scene, "ok": false, "error": error.localizedDescription]
                self.invoke(kind == "prepare" ? "demoPrepared" : "demoResult", value: reply)
                self.writeDemoReport(finished: false, cancelled: false, error: error.localizedDescription)
            }
        }
    }
    private func writeDemoReport(finished: Bool, cancelled: Bool, error: String?) {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        var report = demoHost.report(build: build, session: session, finished: finished, cancelled: cancelled, error: error)
        report["muted"] = muted
        report["click_sound_enabled"] = settings.clickSoundEnabled
        report["selection_sound"] = clickCues.diagnostics()
        report["scene_audio"] = demoSceneAudio
        report["demo_audio"] = demoAudio.diagnosticsSnapshot()
        if !lastMetrics.isEmpty { report["metrics"] = lastMetrics }
        try? FileManager.default.createDirectory(at: reportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let bytes = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: reportDir.appendingPathComponent("recording-demo-latest.json"), options: .atomic)
        }
        save("recording-demo", extra: ["demo_finished": finished, "demo_cancelled": cancelled, "demo_receipts": demoHost.receipts.count])
    }
    private func compactDemoAudio(_ data: [String: Any]) -> [String: Any] {
        let peaks = data["peaks"] as? [String: Any] ?? [:]
        func peak(_ key: String) -> Double {
            if let value = peaks[key] as? Double { return value }
            if let value = peaks[key] as? NSNumber { return value.doubleValue }
            return 0
        }
        func count(_ key: String) -> Int {
            if let value = data[key] as? Int { return value }
            if let value = data[key] as? NSNumber { return value.intValue }
            return 0
        }
        return [
            "scene": data["scene"] as? String ?? "",
            "state": data["state"] as? String ?? "not initialized",
            "muted": data["muted"] as? Bool ?? false,
            "peaks": ["sfx": peak("sfx"), "voice": peak("voice"), "mixed": peak("mixed")],
            "clip_count": count("clip_count"),
            "sfx_clips": count("sfx_clips"),
            "voice_clips": count("voice_clips"),
            "clips_ended": data["clips_ended"] as? Bool ?? false,
            "error": data["error"] as? String ?? NSNull()
        ]
    }
    func json(_ value: Any) -> String {
        guard let bytes = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]), let text = String(data: bytes, encoding: .utf8) else { return "null" }
        return text
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === web, let data = message.body as? [String: Any], let action = data["action"] as? String else { return }
        switch action {
        case "accessibility": menuAccessibility()
        case "ready":
            ready = true; save("ready")
            if let screen = pendingScreen {
                if pendingDemo { beginDemo(screen) } else { begin(screen) }
            }
            else { updateStackControl() }
        case "state":
            guard data["session"] as? Int == session else { return }
            if pendingDemo { return }
            if locationTask != nil {
                let next = (data["selected"] as? [[String: Any]] ?? []).compactMap(DesktopTarget.init(payload:))
                if next != selected.compactMap(DesktopTarget.init(payload:)) || data["type"] as? String != selectedType.rawValue {
                    locationTask?.cancel(); locationTask = nil
                }
            }
            phase = data["phase"] as? String ?? phase; selected = data["selected"] as? [[String: Any]] ?? []; lastInteraction = Date()
            if let raw = data["type"] as? String, let kind = SummonType(rawValue: raw) {
                if selectedType != kind {
                    selectionDetailsKey = ""
                    previewedFallbackIDs = []
                    // Hidden-window rows from one action are not permission to
                    // apply a different action to those unshown windows.
                    knownWindowChoices = [:]
                    needsLocation = [:]
                    previews.reset()
                }
                selectedType = kind
            }
            if phase == "selecting" { captureSelectionIdentities(); sendSelectionDetails() }
            else { previews.reset() }
            if phase == "idle" { hide() }
            save("state", extra: ["type": data["type"] ?? "fusion"])
        case "request-window-list":
            guard !recordingDemo else { return }
            requestWindowList(data)
        case "request-previews":
            guard !recordingDemo else { return }
            requestPreviews(data)
        case "locate-choices":
            guard !recordingDemo else { return }
            locateChoices(data)
        case "request-preview-access":
            guard !recordingDemo else { return }
            requestPreviewAccess(data)
        case "close-window-list":
            if data["session"] as? Int == session, data["request"] as? Int == previews.request?.number {
                previews.reset()
            }
        case "demo-prepare":
            handleDemoStep(data, kind: "prepare")
        case "demo-execute":
            handleDemoStep(data, kind: "execute")
        case "demo-audio-play":
            guard recordingDemo, data["session"] as? Int == session,
                  let scene = data["scene"] as? String, let version = data["version"] as? String else { return }
            let clips = (data["clips"] as? [[String: Any]] ?? []).compactMap(DemoAudioBank.Clip.from)
            demoSceneAudio.append(demoAudio.play(scene: scene, version: version, clips: clips.isEmpty ? nil : clips, muted: muted || (data["muted"] as? Bool ?? false)))
            writeDemoReport(finished: false, cancelled: false, error: nil)
        case "demo-audio-stop":
            guard recordingDemo, data["session"] as? Int == session else { return }
            demoAudio.stop()
        case "demo-audio":
            guard recordingDemo, data["session"] as? Int == session else { return }
            var snap = demoAudio.diagnosticsSnapshot()
            snap["scene"] = data["scene"] as? String ?? snap["scene"] ?? ""
            demoSceneAudio.append(snap)
            writeDemoReport(finished: false, cancelled: false, error: nil)
        case "commit":
            guard !recordingDemo else { return }
            commit(data)
        case "complete":
            guard data["session"] as? Int == session else { return }
            lastMetrics = data["metrics"] as? [String: Any] ?? [:]
            if recordingDemo { demoCompleted = true; demoFailed = false; writeDemoReport(finished: true, cancelled: false, error: nil) }
            save("complete", extra: ["type": data["type"] ?? "fusion"])
        case "selection-sound":
            let payload = data["data"] as? [String: Any] ?? data
            guard active, payload["session"] as? Int == session,
                  let raw = payload["kind"] as? String, let kind = ClickSoundKind(rawValue: raw),
                  settings.clickSoundEnabled, !muted else { return }
            _ = clickCues.play(kind)
            save("selection-sound", extra: ["selection_sound_kind": kind.rawValue])
        case "error":
            if recordingDemo {
                demoFailed = true
                demoError = data["message"] as? String
                writeDemoReport(finished: false, cancelled: false, error: demoError)
            }
            hide(); save("javascript-error", extra: ["message": data["message"] ?? "unknown error"])
        default: break
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { hide(); save("navigation-error", extra: ["message": error.localizedDescription]) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { hide(); save("navigation-error", extra: ["message": error.localizedDescription]) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { hide(); ready = false; webSize = .zero; save("web-process-terminated") }
    func save(_ state: String, extra: [String: Any] = [:]) {
        awaitingAccessibility = !inventory.trusted
        var data: [String: Any] = ["state": state, "phase": phase, "session": session, "ready": ready, "active": active, "timestamp": ISO8601DateFormatter().string(from: Date()),
            "accessibility_trusted": !awaitingAccessibility, "hotkey_status": Int(registration), "real_window_targets": windowCount, "real_dock_targets": dockCount,
            "real_background_app_targets": backgroundAppCount,
            "selected": selected, "transparent": !(panel?.isOpaque ?? true), "click_through": panel?.ignoresMouseEvents ?? true,
            "inventory_diagnostics": inventory.diagnostics,
            "panel_key": panel?.isKeyWindow ?? false, "version": version, "muted": muted, "metrics": lastMetrics,
            "frontmost_before": previousApp?.bundleIdentifier ?? "", "frontmost_current": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
            "does_not_change_source_windows": effectsOnly,
            "recording_demo": recordingDemo,
            "action_pending": committedAction != nil, "action_busy": actionBusy, "action_execution_count": actionExecutionCount,
            "selection_sound": clickCues.diagnostics(), "click_sound_enabled": settings.clickSoundEnabled,
            "hotkey": settings.hotkey.displayString, "hotkey_keycode": settings.hotkey.keyCode,
            "hotkey_modifiers": settings.hotkey.carbonModifiers,
            "hotkey_last_attempt_status": Int(hotkeys?.lastAttemptStatus ?? -1),
            "hotkey_carbon_event_count": hotkeys?.carbonEventCount ?? 0,
            "hotkey_dispatch_count": hotkeys?.dispatchCount ?? 0,
            "hotkey_last_trigger": hotkeys?.lastTrigger ?? "none",
            "login_item_status": loginItem.statusKey,
            "login_item_error_code": loginItem.lastErrorCode as Any? ?? NSNull(),
            "summon_audio": "original separated SFX and Japanese voices; no BGM"]
        if let screen = currentScreen { data["screen"] = DesktopGeometry.json(screen.frame) }
        data.merge(extra) { _, new in new }
        if !qaReports {
            // Keep one operational receipt without document names, paths or unrelated foreground apps.
            for key in ["frontmost_before", "frontmost_current", "inventory_diagnostics", "metrics", "selection_sound", "message"] {
                data.removeValue(forKey: key)
            }
            data["selected"] = selected.map { $0.filter { ["id", "app"].contains($0.key) } }
            data["screen_capture_access"] = WindowPreviews.access
            data["pid"] = ProcessInfo.processInfo.processIdentifier
            data["build"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        }
        try? FileManager.default.createDirectory(at: reportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let bytes = try? JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: reportDir.appendingPathComponent("runtime-latest.json"), options: .atomic)
            if qaReports, state == "complete" || state.contains("error") || state == "ready" || state == "selection-open" { try? bytes.write(to: reportDir.appendingPathComponent("session-\(session)-\(state).json"), options: .atomic) }
        }
    }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        hotkeys?.stop(); clickCues.stopAll(); demoAudio.stop(); stopDemoWork()
        if recordingDemo {
            demoCancelled = true
            demoHost.cleanup()
            writeDemoReport(finished: false, cancelled: true, error: demoFailed ? demoError : nil)
            recordingDemo = false
        } else {
            demoHost.cleanup()
        }
        if let keyMonitor = keyMonitor { NSEvent.removeMonitor(keyMonitor) }; refreshTimer?.invalidate()
    }
}

if CommandLine.arguments.contains(where: { $0.hasPrefix("--qa-") }) {
    FileHandle.standardError.write(Data("公开版本不包含实机验收模式，这些参数不会启动应用。\n".utf8))
    exit(2)
} else if CommandLine.arguments.contains("--self-test") {
    let r = CGRect(x: 0, y: 0, width: 100, height: 100), c = CGRect(x: 25, y: 25, width: 50, height: 50)
    let pieces = DesktopGeometry.subtract(r, by: c)
    precondition(pieces.count == 4 && pieces.reduce(0) { $0 + $1.width * $1.height } == 7500)
    precondition(pieces.allSatisfy { $0.intersection(c).isNull || $0.intersection(c).isEmpty })
    precondition(DesktopGeometry.subtract(r, by: r).isEmpty)
    precondition(DesktopGeometry.subtract(r, by: CGRect(x: 200, y: 0, width: 20, height: 20)) == [r])
    let leftScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
    precondition(DesktopGeometry.local(CGRect(x: -1900, y: 40, width: 200, height: 100), screen: leftScreen, primaryHeight: 1080) == CGRect(x: 20, y: 40, width: 200, height: 100))
    let results: [String: Any] = ["geometry_checks": 5, "geometry_pass": 5,
        "settings": SettingsChecks.selfTest(), "selection_audio": ClickCueBank.selfTest(),
        "recording_demo": RecordingDemo.selfTest()]
    if let bytes = try? JSONSerialization.data(withJSONObject: results, options: [.sortedKeys]),
       let output = String(data: bytes, encoding: .utf8) { print(output) }
} else {
    MainActor.assumeIsolated {
        let app = NSApplication.shared, delegate = DesktopApp()
        app.delegate = delegate; app.run()
    }
}

