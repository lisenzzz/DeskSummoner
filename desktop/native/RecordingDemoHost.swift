import AppKit
import Foundation

/// Isolated live-scene host. Creates and mutates only windows and files owned by
/// this demo session. Does not call DesktopActions, inventory scans, production
/// history, accessibility APIs, browsers, or synthetic global events.
@MainActor
final class RecordingDemoHost {
    struct Failure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    private struct Spec {
        let key: String
        let app: String
        let title: String
        let file: String
        let accent: NSColor
        let paper: NSColor
        let ink: NSColor
        let lines: [String]
    }

    private final class DemoWindow: NSWindow {
        // AppKit tabbing and miniaturize are more reliable when the window can
        // become key; the overlay immediately takes key back so Esc still works.
        override var canBecomeMain: Bool { false }
    }

    private final class DemoChromeWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let specs: [Spec] = [
        Spec(key: "notes", app: "notes", title: "周末手记", file: "weekend-notes.txt",
             accent: NSColor(calibratedRed: 0.93, green: 0.78, blue: 0.32, alpha: 1),
             paper: NSColor(calibratedRed: 0.99, green: 0.97, blue: 0.90, alpha: 1),
             ink: NSColor(calibratedRed: 0.28, green: 0.22, blue: 0.12, alpha: 1),
             lines: ["晨光先到窗台", "把未写完的句子留下", "咖啡凉了也不急"]),
        Spec(key: "plan", app: "safari", title: "发布节奏", file: "release-plan.txt",
             accent: NSColor(calibratedRed: 0.35, green: 0.62, blue: 0.96, alpha: 1),
             paper: NSColor(calibratedRed: 0.94, green: 0.97, blue: 1.0, alpha: 1),
             ink: NSColor(calibratedRed: 0.12, green: 0.22, blue: 0.38, alpha: 1),
             lines: ["周一  镜头与节奏", "周三  字幕与封面", "周五  成片核对"]),
        Spec(key: "code", app: "code", title: "layout.swift", file: "layout.swift.txt",
             accent: NSColor(calibratedRed: 0.42, green: 0.78, blue: 0.62, alpha: 1),
             paper: NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.16, alpha: 1),
             ink: NSColor(calibratedRed: 0.82, green: 0.90, blue: 0.84, alpha: 1),
             lines: ["let inset = safe.insetBy(dx: 18)", "windows.tile(in: inset)", "guard owned(window) else { return }"]),
        Spec(key: "board", app: "video", title: "灵感板", file: "mood-board.txt",
             accent: NSColor(calibratedRed: 0.86, green: 0.42, blue: 0.48, alpha: 1),
             paper: NSColor(calibratedRed: 0.16, green: 0.12, blue: 0.16, alpha: 1),
             ink: NSColor(calibratedRed: 0.98, green: 0.90, blue: 0.88, alpha: 1),
             lines: ["暖色块  ·  夜航", "竖构图留出字幕", "片尾停在窗边"]),
        Spec(key: "chat", app: "chat", title: "资料摘录", file: "clippings.txt",
             accent: NSColor(calibratedRed: 0.55, green: 0.48, blue: 0.92, alpha: 1),
             paper: NSColor(calibratedRed: 0.96, green: 0.95, blue: 0.99, alpha: 1),
             ink: NSColor(calibratedRed: 0.22, green: 0.18, blue: 0.34, alpha: 1),
             lines: ["引用只留必要一句", "图注写清来源", "空白比堆砌更清楚"]),
        Spec(key: "mail", app: "mail", title: "未寄草稿", file: "draft-mail.txt",
             accent: NSColor(calibratedRed: 0.32, green: 0.56, blue: 0.86, alpha: 1),
             paper: NSColor.white,
             ink: NSColor(calibratedWhite: 0.18, alpha: 1),
             lines: ["主题  周末片单", "先看光线，再看字幕", "附件  封面草图"]),
        Spec(key: "memo", app: "claude", title: "后台备忘", file: "background-memo.txt",
             accent: NSColor(calibratedRed: 0.85, green: 0.55, blue: 0.28, alpha: 1),
             paper: NSColor(calibratedRed: 0.99, green: 0.96, blue: 0.92, alpha: 1),
             ink: NSColor(calibratedRed: 0.32, green: 0.20, blue: 0.10, alpha: 1),
             lines: ["窗口仍开着", "只是收到了后面", "点一下就能回来"]),
        Spec(key: "calendar", app: "calendar", title: "本周安排", file: "week-calendar.txt",
             accent: NSColor(calibratedRed: 0.90, green: 0.32, blue: 0.32, alpha: 1),
             paper: NSColor(calibratedRed: 1.0, green: 0.97, blue: 0.96, alpha: 1),
             ink: NSColor(calibratedRed: 0.30, green: 0.12, blue: 0.12, alpha: 1),
             lines: ["周二  对光", "周四  补录", "周六  剪辑"])
    ]

    private var screen: NSScreen?
    private var directory: URL?
    private var backdrop: NSWindow?
    private var listPanel: NSPanel?
    private var windows: [String: NSWindow] = [:]
    private var ownedIDs = Set<String>()
    private struct DocumentRecord {
        let key: String
        let file: URL
        let fileID: String
        let fingerprint: String
        let lineCount: Int
        let lines: [String]
    }

    private var grave: (key: String, file: URL, oldID: String, title: String, fileID: String, fingerprint: String, lineCount: Int)?
    private var documents: [String: DocumentRecord] = [:]
    private var liveEpoch = 0
    private var xyzOrder: [String] = []
    private var ritualHidden: [String] = []
    private var linkFrames: [String: CGRect] = [:]
    private(set) var receipts: [[String: Any]] = []
    private(set) var startedAt = Date()
    private var lastOwnedIDs: [String] = []
    var active: Bool { directory != nil }

    func start(on screen: NSScreen) throws {
        cleanup()
        self.screen = screen
        startedAt = Date()
        receipts = []
        lastOwnedIDs = []
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("summonping-demo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        directory = dir
        liveEpoch += 1
        documents = [:]
        for spec in specs {
            let file = dir.appendingPathComponent(spec.file)
            try spec.lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            documents[spec.key] = try loadDocument(key: spec.key, file: file)
        }
        backdrop = makeBackdrop(screen: screen)
        backdrop?.orderFrontRegardless()
    }

    func prepare(scene: String) async throws -> [String: Any] {
        try ensureLive()
        guard let screen else { throw Failure(detail: "演示宿主未启动") }
        hideList()
        try await restoreSceneResidue()
        try ensureLive()
        switch scene {
        case "fusion":
            try show(["plan", "notes"], layout: RecordingDemo.clusterFrames(count: 2, safe: overlaySafe(screen)))
        case "synchro":
            try show(["notes", "plan", "code", "mail"], layout: scattered(count: 4, screen: screen))
        case "xyz":
            xyzOrder = ["plan", "code", "notes"]
            try show(xyzOrder, layout: RecordingDemo.clusterFrames(count: 3, safe: overlaySafe(screen)))
        case "ritual":
            try show(["notes", "plan", "code", "mail"], layout: scattered(count: 4, screen: screen))
        case "link":
            try show(["notes", "plan", "code"], layout: RecordingDemo.clusterFrames(count: 3, safe: overlaySafe(screen)))
        case "normal":
            try show(["memo"], layout: RecordingDemo.clusterFrames(count: 1, safe: overlaySafe(screen)))
            try await miniaturize("memo")
            showList(title: "后台备忘", rows: ["后台备忘"])
        case "tribute":
            try show(["board", "chat"], layout: RecordingDemo.clusterFrames(count: 2, safe: overlaySafe(screen)))
        case "revive":
            guard grave != nil else { throw Failure(detail: "没有可苏生的演示记录") }
            hideAllWindows()
            showList(title: "最近关闭", rows: [grave?.title ?? "灵感板"])
        default:
            throw Failure(detail: "未知演示段落")
        }
        try await settle()
        try ensureLive()
        return snapshotPayload(scene: scene)
    }

    func execute(scene: String) async throws -> [String: Any] {
        try ensureLive()
        let before = snapshotPayload(scene: scene)
        switch scene {
        case "fusion": try await fuse()
        case "synchro": try await tileSynchro()
        case "xyz": try await stackXYZ()
        case "ritual": try await performRitual()
        case "link": try await performLink()
        case "normal": try await raiseNormal()
        case "tribute": try await closeTribute()
        case "revive": try await reviveBoard()
        default: throw Failure(detail: "未知演示段落")
        }
        try await settle()
        try ensureLive()
        let after = snapshotPayload(scene: scene)
        var receipt: [String: Any] = [
            "scene": scene,
            "ok": true,
            "before": before["windows"] ?? [],
            "after": after["windows"] ?? [],
            "tabs": after["tabCount"] ?? 0,
            "grave": gravePayload()
        ]
        if scene == "tribute" || scene == "revive" { receipt["document"] = gravePayload() }
        receipts.append(receipt)
        var payload = after
        payload["receipt"] = receipt
        payload["ok"] = true
        return payload
    }

    func cleanup() {
        liveEpoch += 1
        hideList()
        if !ownedIDs.isEmpty { lastOwnedIDs = Array(ownedIDs).sorted() }
        for window in windows.values {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()
        ownedIDs.removeAll()
        grave = nil
        documents = [:]
        xyzOrder = []
        ritualHidden = []
        linkFrames = [:]
        backdrop?.orderOut(nil)
        backdrop?.close()
        backdrop = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
        screen = nil
    }

    func report(build: String, session: Int, finished: Bool, cancelled: Bool, error: String?) -> [String: Any] {
        [
            "build": build,
            "session": session,
            "order": RecordingDemo.order,
            "started": ISO8601DateFormatter().string(from: startedAt),
            "ended": ISO8601DateFormatter().string(from: Date()),
            "finished": finished,
            "cancelled": cancelled,
            "error": error as Any? ?? NSNull(),
            "receipts": receipts,
            "owned_window_ids": (ownedIDs.isEmpty ? lastOwnedIDs : Array(ownedIDs).sorted()),
            "cleaned": directory == nil,
            "isolation": "same-process AppKit demo windows only; production DesktopActions unused"
        ]
    }

    private func overlaySafe(_ screen: NSScreen) -> CGRect {
        let frame = screen.frame, visible = screen.visibleFrame
        return CGRect(x: visible.minX - frame.minX, y: frame.maxY - visible.maxY, width: visible.width, height: visible.height)
    }

    private func primaryHeight() -> CGFloat {
        NSScreen.screens.first?.frame.maxY ?? screen?.frame.maxY ?? 0
    }

    private func scattered(count: Int, screen: NSScreen) -> [CGRect] {
        var frames = RecordingDemo.clusterFrames(count: count, safe: overlaySafe(screen))
        if frames.count >= 4 {
            frames[3].origin.x += 36
            frames[3].origin.y += 28
        }
        if frames.count >= 2 {
            frames[0].origin.x -= 22
            frames[1].origin.y -= 16
        }
        return frames.map { RecordingDemo.clamp($0, in: overlaySafe(screen)) }
    }

    private func makeBackdrop(screen: NSScreen) -> NSWindow {
        let window = DemoChromeWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = true
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = true
        window.contentView = GradientView(frame: CGRect(origin: .zero, size: screen.frame.size))
        window.setFrame(screen.frame, display: true)
        return window
    }

    private func spec(for key: String) throws -> Spec {
        guard let spec = specs.first(where: { $0.key == key }) else { throw Failure(detail: "演示窗口不存在") }
        return spec
    }

    private func window(for key: String) throws -> NSWindow {
        if let existing = windows[key] { return existing }
        guard let directory, let screen else { throw Failure(detail: "演示宿主未启动") }
        let spec = try spec(for: key)
        let window = try makeWindow(spec: spec, file: directory.appendingPathComponent(spec.file), screen: screen)
        windows[key] = window
        remember(window)
        return window
    }

    private func makeWindow(spec: Spec, file: URL, screen: NSScreen) throws -> NSWindow {
        let loaded = try loadDocument(key: spec.key, file: file)
        documents[spec.key] = loaded
        let window = DemoWindow(
            contentRect: CGRect(x: 0, y: 0, width: RecordingDemo.windowSize.width, height: RecordingDemo.windowSize.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = spec.title
        window.representedURL = file
        window.tabbingMode = .disallowed
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isRestorable = false
        let view = DocumentView(kind: spec.key, title: spec.title, file: spec.file, accent: spec.accent, paper: spec.paper, ink: spec.ink, lines: loaded.lines)
        window.contentView = view
        guard view.lines == loaded.lines, !view.lines.isEmpty else { throw Failure(detail: "演示文档未能显示文件内容") }
        window.setFrame(screen.visibleFrame.insetBy(dx: 80, dy: 80), display: false)
        return window
    }

    private func loadDocument(key: String, file: URL) throws -> DocumentRecord {
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure(detail: "演示文档无法打开") }
        let text: String
        do { text = try String(contentsOf: file, encoding: .utf8) }
        catch { throw Failure(detail: "演示文档无法打开") }
        let lines = RecordingDemo.documentLines(text)
        guard !lines.isEmpty else { throw Failure(detail: "演示文档内容为空") }
        let fileID = fileIdentity(file)
        guard !fileID.isEmpty else { throw Failure(detail: "演示文档缺少稳定标识") }
        return DocumentRecord(key: key, file: file, fileID: fileID, fingerprint: RecordingDemo.fingerprint(text), lineCount: lines.count, lines: lines)
    }

    private func fileIdentity(_ file: URL) -> String {
        let values = try? file.resourceValues(forKeys: [.fileResourceIdentifierKey, .documentIdentifierKey])
        if let identifier = values?.fileResourceIdentifier { return String(describing: identifier) }
        if let identifier = values?.documentIdentifier { return "doc-\(identifier)" }
        return ""
    }

    private func ensureLive() throws {
        try Task.checkCancellation()
        guard active, liveEpoch > 0 else { throw Failure(detail: "演示已取消") }
    }

    private func remember(_ window: NSWindow) {
        ownedIDs.insert(id(of: window))
    }

    private func id(of window: NSWindow) -> String { "demo-win-\(window.windowNumber)" }

    private func requireOwned(_ window: NSWindow) throws {
        guard windows.values.contains(where: { $0 === window }) else {
            throw Failure(detail: "拒绝操作非本次演示窗口")
        }
    }

    private func show(_ keys: [String], layout: [CGRect]) throws {
        try ensureLive()
        hideAllWindows()
        guard let screen else { throw Failure(detail: "缺少演示屏幕") }
        for (index, key) in keys.enumerated() {
            let window = try window(for: key)
            try requireOwned(window)
            if window.isMiniaturized { window.deminiaturize(nil) }
            let local = layout[min(index, layout.count - 1)]
            window.setFrame(RecordingDemo.cocoaFrame(overlayLocal: local, screenFrame: screen.frame, primaryHeight: primaryHeight()), display: true)
            window.orderFrontRegardless()
        }
    }

    private func hideAllWindows() {
        for window in windows.values where !window.isMiniaturized {
            window.orderOut(nil)
        }
    }

    private func miniaturize(_ key: String) async throws {
        try ensureLive()
        guard let window = windows[key] else { throw Failure(detail: "演示窗口缺失") }
        try requireOwned(window)
        window.miniaturize(nil)
        try await wait(timeout: 2.0) { window.isMiniaturized }
        try ensureLive()
        guard window.isMiniaturized else { throw Failure(detail: "演示窗口未能收起") }
    }

    private func deminiaturize(_ key: String) async throws {
        try ensureLive()
        guard let window = windows[key] else { throw Failure(detail: "演示窗口缺失") }
        try requireOwned(window)
        window.deminiaturize(nil)
        window.orderFrontRegardless()
        try await wait(timeout: 2.0) { !window.isMiniaturized && window.isVisible }
        try ensureLive()
        guard !window.isMiniaturized, window.isVisible else { throw Failure(detail: "演示窗口未能展开") }
    }

    private func fuse() async throws {
        guard let first = windows["plan"], let second = windows["notes"] else { throw Failure(detail: "融合窗口缺失") }
        try requireOwned(first); try requireOwned(second)
        first.tabbingMode = .preferred
        second.tabbingMode = .preferred
        first.addTabbedWindow(second, ordered: .above)
        first.orderFrontRegardless()
        try await settle()
        try ensureLive()
        let tabs = first.tabbedWindows ?? []
        guard tabs.count >= 2, first.tabGroup != nil else { throw Failure(detail: "融合后未能形成可切换标签") }
        guard let group = first.tabGroup else { throw Failure(detail: "融合后未能形成可切换标签") }
        var seenTitles = Set<String>()
        for tab in tabs {
            group.selectedWindow = tab
            tab.orderFrontRegardless()
            try await Task.sleep(nanoseconds: 450_000_000)
            try ensureLive()
            guard group.selectedWindow === tab, tab.isVisible else { throw Failure(detail: "融合标签未能切换到可见内容") }
            seenTitles.insert(tab.title)
        }
        guard seenTitles.contains(first.title), seenTitles.contains(second.title) else {
            throw Failure(detail: "融合标签切换未读回两份演示内容")
        }
        group.selectedWindow = first
        first.orderFrontRegardless()
    }

    private func tileSynchro() async throws {
        guard let screen else { throw Failure(detail: "缺少演示屏幕") }
        let selected = ["notes", "plan", "code"]
        let tiles = RecordingDemo.tileFrames(count: 3, safe: overlaySafe(screen))
        let bystander = windows["mail"]?.frame
        for (index, key) in selected.enumerated() {
            guard let window = windows[key] else { throw Failure(detail: "同调窗口缺失") }
            try requireOwned(window)
            window.setFrame(RecordingDemo.cocoaFrame(overlayLocal: tiles[index], screenFrame: screen.frame, primaryHeight: primaryHeight()), display: true, animate: true)
        }
        try await settle()
        try ensureLive()
        if let mail = windows["mail"], let bystander, mail.frame != bystander {
            throw Failure(detail: "未选演示窗被移动")
        }
        for (index, key) in selected.enumerated() {
            guard let window = windows[key] else { throw Failure(detail: "同调窗口缺失") }
            let expected = RecordingDemo.cocoaFrame(overlayLocal: tiles[index], screenFrame: screen.frame, primaryHeight: primaryHeight())
            if abs(window.frame.minX - expected.minX) > 3 || abs(window.frame.width - expected.width) > 3 {
                throw Failure(detail: "同调平铺未读回目标几何")
            }
        }
    }

    private func stackXYZ() async throws {
        guard xyzOrder.count >= 2, let topKey = xyzOrder.last, let top = windows[topKey] else {
            throw Failure(detail: "超量窗口缺失")
        }
        try requireOwned(top)
        top.orderFrontRegardless()
        for key in xyzOrder.dropLast() { try await miniaturize(key) }
        try await settle()
        guard !top.isMiniaturized, top.isVisible else { throw Failure(detail: "超量顶层不可见") }
        for key in xyzOrder.dropLast() {
            guard windows[key]?.isMiniaturized == true else { throw Failure(detail: "超量下层未收起") }
        }
        try await hold(RecordingDemo.xyzTopHold)
        if xyzOrder.count >= 2 {
            let next = xyzOrder[xyzOrder.count - 2]
            try await deminiaturize(next)
            try await miniaturize(topKey)
            try await Task.sleep(nanoseconds: 500_000_000)
            try ensureLive()
            try await deminiaturize(topKey)
            try await miniaturize(next)
        }
        for key in xyzOrder { try await deminiaturize(key) }
    }

    private func performRitual() async throws {
        ritualHidden = ["code", "mail"]
        for key in ritualHidden { try await miniaturize(key) }
        for key in ["notes", "plan"] {
            guard let window = windows[key], window.isVisible, !window.isMiniaturized else {
                throw Failure(detail: "仪式保留窗不可见")
            }
        }
        try await hold(RecordingDemo.ritualHold)
        for key in ritualHidden { try await deminiaturize(key) }
    }

    private func performLink() async throws {
        linkFrames = [:]
        for key in ["notes", "plan", "code"] {
            guard let window = windows[key] else { throw Failure(detail: "连接窗口缺失") }
            linkFrames[key] = window.frame
            try await miniaturize(key)
        }
        try await hold(RecordingDemo.linkHold)
        for key in ["notes", "plan", "code"] {
            try await deminiaturize(key)
            if let frame = linkFrames[key] { windows[key]?.setFrame(frame, display: true) }
        }
        for key in ["notes", "plan", "code"] {
            guard let window = windows[key], let frame = linkFrames[key],
                  abs(window.frame.minX - frame.minX) < 3, abs(window.frame.minY - frame.minY) < 3 else {
                throw Failure(detail: "连接未能恢复原位")
            }
        }
    }

    private func raiseNormal() async throws {
        hideList()
        try await deminiaturize("memo")
    }

    private func closeTribute() async throws {
        try ensureLive()
        guard let directory else { throw Failure(detail: "演示目录缺失") }
        let file = directory.appendingPathComponent("mood-board.txt")
        guard let board = windows["board"], let chat = windows["chat"] else { throw Failure(detail: "上级窗口缺失") }
        try requireOwned(board); try requireOwned(chat)
        let before = try loadDocument(key: "board", file: file)
        guard let view = board.contentView as? DocumentView, view.lines == before.lines else {
            throw Failure(detail: "上级关闭前窗口内容与文件不一致")
        }
        let oldID = id(of: board)
        board.close()
        chat.close()
        windows["board"] = nil
        windows["chat"] = nil
        try await settle()
        try ensureLive()
        let after = try loadDocument(key: "board", file: file)
        guard after.fileID == before.fileID, after.fingerprint == before.fingerprint, after.lines == before.lines else {
            throw Failure(detail: "上级关闭后临时文档标识或内容变化")
        }
        grave = (key: "board", file: file, oldID: oldID, title: "灵感板", fileID: after.fileID, fingerprint: after.fingerprint, lineCount: after.lineCount)
        documents["board"] = after
    }

    private func reviveBoard() async throws {
        try ensureLive()
        guard let grave, let screen else { throw Failure(detail: "没有可苏生的演示记录") }
        hideList()
        let loaded = try loadDocument(key: "board", file: grave.file)
        guard loaded.fileID == grave.fileID, loaded.fingerprint == grave.fingerprint, loaded.lineCount == grave.lineCount else {
            throw Failure(detail: "苏生未能从同一临时文档读回内容")
        }
        let spec = try spec(for: "board")
        let window = try makeWindow(spec: spec, file: grave.file, screen: screen)
        let local = RecordingDemo.clusterFrames(count: 1, safe: overlaySafe(screen))[0]
        window.setFrame(RecordingDemo.cocoaFrame(overlayLocal: local, screenFrame: screen.frame, primaryHeight: primaryHeight()), display: true)
        windows["board"] = window
        remember(window)
        window.orderFrontRegardless()
        try await settle()
        try ensureLive()
        let readback = try loadDocument(key: "board", file: grave.file)
        guard let view = window.contentView as? DocumentView else { throw Failure(detail: "苏生窗口未能显示文档") }
        let urlMatch = window.representedURL?.standardizedFileURL == grave.file.standardizedFileURL
        let contentMatch = view.lines == readback.lines && readback.fingerprint == grave.fingerprint && readback.fileID == grave.fileID
        guard id(of: window) != grave.oldID, window.isVisible, urlMatch, contentMatch else {
            throw Failure(detail: "苏生未得到新的演示窗口或内容读回失败")
        }
        documents["board"] = readback
    }

    private func restoreSceneResidue() async throws {
        try ensureLive()
        if let plan = windows["plan"], let notes = windows["notes"], (plan.tabbedWindows?.count ?? 0) > 1 {
            notes.moveTabToNewWindow(nil)
            plan.tabbingMode = .disallowed
            notes.tabbingMode = .disallowed
        }
        for key in Array(windows.keys) {
            try ensureLive()
            if windows[key]?.isMiniaturized == true { try await deminiaturize(key) }
        }
        try ensureLive()
    }

    private func showList(title: String, rows: [String]) {
        guard let screen else { return }
        hideList()
        let safe = overlaySafe(screen)
        let width: CGFloat = 280, rowH: CGFloat = 44
        let height = 36 + CGFloat(rows.count) * rowH
        let local = CGRect(x: safe.midX - width / 2, y: safe.midY - height / 2, width: width, height: height)
        let cocoa = RecordingDemo.cocoaFrame(overlayLocal: local, screenFrame: screen.frame, primaryHeight: primaryHeight())
        let panel = NSPanel(contentRect: cocoa, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.contentView = ListView(title: title, rows: rows)
        panel.orderFrontRegardless()
        listPanel = panel
    }

    private func hideList() {
        listPanel?.orderOut(nil)
        listPanel?.close()
        listPanel = nil
    }

    private func snapshotPayload(scene: String) -> [String: Any] {
        guard let screen else { return ["scene": scene, "windows": []] }
        var rows: [[String: Any]] = []
        let keys = (RecordingDemo.sceneWindows[scene] ?? []) + (RecordingDemo.bystanders[scene] ?? [])
        for key in keys {
            guard let spec = specs.first(where: { $0.key == key }) else { continue }
            if (scene == "revive" && windows[key] == nil) || (scene == "normal" && windows[key]?.isMiniaturized == true),
               let list = listPanel {
                let local = RecordingDemo.overlayLocal(cocoaFrame: list.frame, screenFrame: screen.frame, primaryHeight: primaryHeight())
                let windowID = windows[key].map(id(of:)) ?? "demo-grave-\(key)"
                rows.append(row(id: windowID, app: spec.app, title: spec.title, local: local, miniaturized: scene == "normal", visible: true, tabs: 0, document: spec.file, fileID: documents[key]?.fileID ?? grave?.fileID, fingerprint: documents[key]?.fingerprint ?? grave?.fingerprint, lineCount: documents[key]?.lineCount ?? grave?.lineCount))
                continue
            }
            guard let window = windows[key] else { continue }
            let local = RecordingDemo.overlayLocal(cocoaFrame: window.frame, screenFrame: screen.frame, primaryHeight: primaryHeight())
            rows.append(row(
                id: id(of: window), app: spec.app, title: spec.title, local: local,
                miniaturized: window.isMiniaturized, visible: window.isVisible,
                tabs: window.tabbedWindows?.count ?? 1, document: spec.file,
                fileID: documents[key]?.fileID, fingerprint: documents[key]?.fingerprint,
                lineCount: documents[key]?.lineCount
            ))
        }
        return [
            "scene": scene,
            "windows": rows,
            "tabCount": windows["plan"]?.tabbedWindows?.count ?? 0,
            "select": RecordingDemo.sceneWindows[scene] ?? []
        ]
    }

    private func row(id: String, app: String, title: String, local: CGRect, miniaturized: Bool, visible: Bool, tabs: Int, document: String, fileID: String? = nil, fingerprint: String? = nil, lineCount: Int? = nil) -> [String: Any] {
        var payload: [String: Any] = [
            "id": id, "app": app, "title": title,
            "rect": ["x": local.minX, "y": local.minY, "w": local.width, "h": local.height],
            "anchor": ["x": local.midX, "y": local.minY + 18],
            "miniaturized": miniaturized, "visible": visible, "tabs": tabs, "document": document
        ]
        if let fileID { payload["file_id"] = fileID }
        if let fingerprint { payload["fingerprint"] = fingerprint }
        if let lineCount { payload["line_count"] = lineCount }
        if let appIcon = DemoIconProvider.dataURL(for: app) { payload["appIcon"] = appIcon }
        return payload
    }

    private func gravePayload() -> [String: Any] {
        guard let grave else { return [:] }
        var payload: [String: Any] = [
            "document": grave.file.lastPathComponent,
            "old_id": grave.oldID,
            "title": grave.title,
            "file_id": grave.fileID,
            "fingerprint": grave.fingerprint,
            "line_count": grave.lineCount
        ]
        if let window = windows["board"] {
            payload["new_id"] = id(of: window)
            payload["url_match"] = window.representedURL?.standardizedFileURL == grave.file.standardizedFileURL
            if let view = window.contentView as? DocumentView {
                payload["content_match"] = view.lines == documents["board"]?.lines && documents["board"]?.fingerprint == grave.fingerprint
            }
        }
        return payload
    }

    private func settle() async throws {
        try await hold(0.18)
    }

    private func hold(_ seconds: TimeInterval) async throws {
        try ensureLive()
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        try ensureLive()
    }

    private func wait(timeout: TimeInterval, _ condition: () -> Bool) async throws {
        let limit = Date().addingTimeInterval(timeout)
        while !condition() {
            try ensureLive()
            if Date() >= limit { return }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        try ensureLive()
    }
}

private final class GradientView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let colors = [
            NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.16, green: 0.18, blue: 0.26, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.14, alpha: 1).cgColor
        ] as CFArray
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.55, 1]) else { return }
        NSGraphicsContext.current?.cgContext.drawLinearGradient(
            gradient,
            start: CGPoint(x: bounds.midX, y: bounds.maxY),
            end: CGPoint(x: bounds.midX, y: bounds.minY),
            options: []
        )
    }
}

private final class DocumentView: NSView {
    private let kind: String
    private let title: String
    private let file: String
    private let accent: NSColor
    private let paper: NSColor
    private let ink: NSColor
    let lines: [String]

    init(kind: String, title: String, file: String, accent: NSColor, paper: NSColor, ink: NSColor, lines: [String]) {
        self.kind = kind
        self.title = title
        self.file = file
        self.accent = accent
        self.paper = paper
        self.ink = ink
        self.lines = lines
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        paper.setFill()
        bounds.fill()
        accent.setFill()
        CGRect(x: 0, y: bounds.height - 6, width: bounds.width, height: 6).fill()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold),
            .foregroundColor: ink
        ]
        (title as NSString).draw(at: CGPoint(x: 20, y: bounds.height - 40), withAttributes: titleAttrs)
        let fileAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: ink.withAlphaComponent(0.5)
        ]
        (file as NSString).draw(at: CGPoint(x: 20, y: bounds.height - 58), withAttributes: fileAttrs)
        switch kind {
        case "code": drawCode()
        case "board": drawBoard()
        case "calendar": drawCalendar()
        case "mail": drawMail()
        case "chat": drawChat()
        case "plan": drawPlan()
        default: drawNotes()
        }
    }

    private func drawNotes() {
        ink.withAlphaComponent(0.08).setStroke()
        for i in 0..<6 {
            let y = bounds.height - 78 - CGFloat(i) * 20
            NSBezierPath.strokeLine(from: CGPoint(x: 20, y: y), to: CGPoint(x: bounds.width - 20, y: y))
        }
        let lineAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: ink.withAlphaComponent(0.9)
        ]
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 22, y: bounds.height - 96 - CGFloat(index) * 20), withAttributes: lineAttrs)
        }
    }

    private func drawPlan() {
        for (index, line) in lines.enumerated() {
            let y = bounds.height - 92 - CGFloat(index) * 32
            accent.withAlphaComponent(index == 1 ? 0.22 : 0.12).setFill()
            NSBezierPath(roundedRect: CGRect(x: 18, y: y - 8, width: bounds.width - 36, height: 28), xRadius: 7, yRadius: 7).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium),
                .foregroundColor: ink
            ]
            (line as NSString).draw(at: CGPoint(x: 28, y: y - 2), withAttributes: attrs)
        }
    }

    private func drawCode() {
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for (index, line) in lines.enumerated() {
            let y = bounds.height - 92 - CGFloat(index) * 22
            let num: [NSAttributedString.Key: Any] = [.font: mono, .foregroundColor: ink.withAlphaComponent(0.35)]
            ("\(index + 12)" as NSString).draw(at: CGPoint(x: 18, y: y), withAttributes: num)
            let attrs: [NSAttributedString.Key: Any] = [.font: mono, .foregroundColor: ink]
            (line as NSString).draw(at: CGPoint(x: 46, y: y), withAttributes: attrs)
        }
    }

    private func drawBoard() {
        let chips: [(NSColor, CGRect)] = [
            (accent, CGRect(x: 20, y: 28, width: 78, height: 78)),
            (NSColor(calibratedRed: 0.95, green: 0.72, blue: 0.38, alpha: 1), CGRect(x: 108, y: 46, width: 64, height: 60)),
            (NSColor(calibratedRed: 0.42, green: 0.58, blue: 0.78, alpha: 1), CGRect(x: 182, y: 28, width: 86, height: 78))
        ]
        for (color, rect) in chips {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10).fill()
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: ink
        ]
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 20, y: bounds.height - 86 - CGFloat(index) * 18), withAttributes: attrs)
        }
    }

    private func drawChat() {
        for (index, line) in lines.enumerated() {
            let y = bounds.height - 96 - CGFloat(index) * 30
            let width = min(bounds.width - 56, CGFloat(line.count) * 13 + 24)
            accent.withAlphaComponent(index == 1 ? 0.28 : 0.16).setFill()
            NSBezierPath(roundedRect: CGRect(x: 20, y: y - 6, width: width, height: 26), xRadius: 10, yRadius: 10).fill()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: ink
            ]
            (line as NSString).draw(at: CGPoint(x: 30, y: y - 1), withAttributes: attrs)
        }
    }

    private func drawMail() {
        ink.withAlphaComponent(0.12).setFill()
        CGRect(x: 20, y: bounds.height - 78, width: bounds.width - 40, height: 1).fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: ink
        ]
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 22, y: bounds.height - 104 - CGFloat(index) * 22), withAttributes: attrs)
        }
        accent.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: CGRect(x: 20, y: 18, width: 92, height: 24), xRadius: 6, yRadius: 6).fill()
        ("封面草图" as NSString).draw(at: CGPoint(x: 32, y: 22), withAttributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: ink
        ])
    }

    private func drawCalendar() {
        let labels = ["二", "三", "四", "五", "六"]
        for (index, label) in labels.enumerated() {
            let x = 20 + CGFloat(index) * 50
            accent.withAlphaComponent(index == 1 || index == 3 ? 0.28 : 0.12).setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: 36, width: 42, height: 52), xRadius: 8, yRadius: 8).fill()
            (label as NSString).draw(at: CGPoint(x: x + 14, y: 64), withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: ink
            ])
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: ink.withAlphaComponent(0.88)
        ]
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 20, y: bounds.height - 86 - CGFloat(index) * 18), withAttributes: attrs)
        }
    }
}

private final class ListView: NSView {
    private let title: String
    private let rows: [String]

    init(title: String, rows: [String]) {
        self.title = title
        self.rows = rows
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.12, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14).fill()
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 0.86, alpha: 1)
        ]
        (title as NSString).draw(at: CGPoint(x: 16, y: bounds.height - 26), withAttributes: titleAttrs)
        let rowAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        for (index, row) in rows.enumerated() {
            let y = bounds.height - 36 - CGFloat(index + 1) * 44
            NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
            NSBezierPath(roundedRect: CGRect(x: 10, y: y, width: bounds.width - 20, height: 38), xRadius: 9, yRadius: 9).fill()
            (row as NSString).draw(at: CGPoint(x: 22, y: y + 10), withAttributes: rowAttrs)
        }
    }
}
