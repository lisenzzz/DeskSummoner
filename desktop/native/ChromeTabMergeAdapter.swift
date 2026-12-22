import AppKit
import ApplicationServices
import CoreGraphics

/// Chrome has native tab moves (not a whole-process Merge All Windows command).
/// We address only the explicitly selected process/window identities and never
/// inspect page contents, URLs, histories, extensions or the clipboard.
@MainActor
enum ChromeTabMergeAdapter {
    private static let appID = "com.google.Chrome"
    private static let budget = 160
    private static var nativeMenuIssue = ""
    private static var nativeReadIssue = ""
    private static var nativeVerifyIssue = ""
    private struct CGRow {
        let id: UInt32
        let title: String?
        let frame: CGRect
        let layer: Int
    }
    private struct Tab {
        let ax: AXUIElement
        let label: String
        let active: Bool
    }
    private struct WindowState {
        let id: UInt32
        let ax: AXUIElement
        let title: String
        let frame: CGRect
        let minimized: Bool
        let tabs: [Tab]
        var labels: [String] { tabs.map(\.label).sorted() }
        var activeLabel: String? {
            let active = tabs.filter(\.active)
            return active.count == 1 ? active[0].label : nil
        }
    }
    private struct Scope {
        let windows: [UInt32: WindowState]
        let potentialIDs: Set<UInt32>
        let raw: [UInt32: CGRow]
        let onscreen: Set<UInt32>
        let launch: Date
    }
    private struct WindowInfo {
        let ax: AXUIElement
        let explicitID: UInt32?
        let title: String
        let frame: CGRect
        let minimized: Bool
    }
    private struct Plan {
        let selected: [DesktopWindowSnapshot]
        let ids: [UInt32]
        let scope: Scope
        var destination: UInt32 { ids[0] }
        var sources: [UInt32] { Array(ids.dropFirst()) }
    }

    private static func value(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr as CFString, &result) == .success ? result : nil
    }
    private static func element(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw = raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }
    private static func belongs(_ ax: AXUIElement, pid: pid_t) -> Bool {
        var found: pid_t = 0
        return AXUIElementGetPid(ax, &found) == .success && found == pid
    }
    private static func actions(_ ax: AXUIElement) -> Set<String> {
        var names: CFArray?
        guard AXUIElementCopyActionNames(ax, &names) == .success else { return [] }
        return Set(names as? [String] ?? [])
    }
    private static func root(_ owner: NSRunningApplication) -> AXUIElement {
        let result = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(result, 0.30)
        return result
    }
    private static func bounds(_ ax: AXUIElement) -> CGRect? {
        guard let position = value(ax, kAXPositionAttribute), let dimensions = value(ax, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(position, to: AXValue.self), .cgPoint, &p),
              AXValueGetValue(unsafeBitCast(dimensions, to: AXValue.self), .cgSize, &s) else { return nil }
        let r = CGRect(origin: p, size: s)
        return r.origin.x.isFinite && r.origin.y.isFinite && r.width.isFinite && r.height.isFinite &&
            r.width > 0 && r.height > 0 ? r : nil
    }
    private static func sameFrame(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(a.minX-b.minX) <= tolerance && abs(a.minY-b.minY) <= tolerance &&
            abs(a.width-b.width) <= tolerance && abs(a.height-b.height) <= tolerance
    }
    private static func rawCG(pid: pid_t, onScreen: Bool) -> [CGRow]? {
        let options: CGWindowListOption = onScreen ? [.optionOnScreenOnly,.excludeDesktopElements] : [.optionAll,.excludeDesktopElements]
        guard let all = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return all.compactMap { item in
            guard (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let id = (item[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let layer = (item[kCGWindowLayer as String] as? NSNumber)?.intValue, (0...3).contains(layer),
                  let raw = item[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width.isFinite, frame.height.isFinite
            else { return nil }
            // The on-screen list can retain zero-area/transparent animation
            // surfaces during native tab close. They are not visible windows.
            if onScreen && (frame.width <= 1 || frame.height <= 1 ||
                ((item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) <= 0.01) { return nil }
            let title = item[kCGWindowName as String] as? String
            return CGRow(id: id, title: title?.isEmpty == false ? title : nil, frame: frame, layer: layer)
        }
    }
    private static func knownBacking(_ row: CGRow, onscreen: Set<UInt32>) -> Bool {
        guard row.layer == 0, row.title == nil, let primary = NSScreen.screens.first else { return false }
        let displays = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primary.frame.maxY-$0.frame.maxY,
                                                       width: $0.frame.width, height: $0.frame.height) }
        // Actual isolated Chrome 158 exposes two untitled 1x1 layer-0
        // compositor placeholders at (0,0) for each ordinary browser window.
        // The final native move retires the old source's two placeholders.
        // This applies only after real AX windows have been matched, and only
        // when a separate on-screen inventory confirms the surface is hidden.
        if !onscreen.contains(row.id), row.frame.origin == .zero,
           row.frame.width == 1, row.frame.height == 1 { return true }
        if (20...34).contains(row.frame.height), displays.contains(where: {
            abs($0.width-row.frame.width)<=2 && abs($0.minX-row.frame.minX)<=2 && abs($0.minY-row.frame.minY)<=4
        }) { return true }
        return abs(row.frame.width-64)<=0.5 && abs(row.frame.height-64)<=0.5 && !onscreen.contains(row.id) &&
            displays.contains { display in
                (abs(display.minX-row.frame.minX)<=1 || abs(display.maxX-row.frame.maxX)<=1) &&
                    row.frame.minY>=display.minY-1 && row.frame.maxY<=display.maxY+1
            }
    }

    /// Chrome's title-bar/vertical-strip containers can be several levels
    /// deep. Traverse only window-chrome structural roles, never AXWebArea,
    /// text controls, documents, or any webpage accessibility subtree.
    private static let branches: Set<String> = ["AXWindow","AXGroup","AXSplitGroup","AXScrollArea","AXToolbar",
                                                "AXTabGroup","AXRadioGroup","AXLayoutArea","AXLayoutItem"]
    private static func children(_ ax: AXUIElement) -> [AXUIElement]? {
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(ax, kAXChildrenAttribute as CFString, &raw)
        if status == .noValue || status == .attributeUnsupported { return [] }
        guard status == .success else { return nil }
        return raw as? [AXUIElement]
    }

    /// Chrome's real AX tab title/description append volatile memory usage;
    /// discard only the exact localized browser-generated numeric suffix.
    /// Do not generally strip punctuation or truncate the actual tab title.
    private static func tabLabel(_ raw: String) -> String {
        let pattern = #" - (?:[Mm]emory usage|内存用量|記憶體用量|記憶體使用量) - [0-9]+(?:[.,][0-9]+)?[\s ]*(?:B|KB|MB|GB|TB)$"#
        guard let range = raw.range(of:pattern,options:.regularExpression) else { return raw }
        return String(raw[..<range.lowerBound])
    }

    private static func tabControls(_ group: AXUIElement, pid: pid_t) -> [Tab]? {
        var output: [Tab] = [], queue: [(AXUIElement, Int)] = [(group,0)]
        var visited = 0
        while !queue.isEmpty {
            let (node, depth) = queue.removeFirst(); visited += 1
            guard visited <= 420, depth <= 12, belongs(node, pid: pid),
                  let role = value(node, kAXRoleAttribute) as? String else { return nil }
            if role == kAXRadioButtonRole && value(node,kAXSubroleAttribute) as? String == "AXTabButton" {
                let title = (value(node,kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
                let description = (value(node,kAXDescriptionAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
                guard let raw = title ?? description, raw.count <= 1200, actions(node).contains("AXShowMenu") else { return nil }
                let label = tabLabel(raw)
                guard !label.isEmpty else { return nil }
                let active = (value(node,"AXSelected") as? NSNumber)?.boolValue ??
                    (value(node,kAXValueAttribute) as? NSNumber)?.boolValue ?? false
                if !output.contains(where: { CFEqual($0.ax,node) }) { output.append(Tab(ax: node,label: label,active: active)) }
                guard output.count <= budget else { return nil }
                continue
            }
            guard branches.contains(role) else { continue }
            guard depth < 12, let descendants = children(node), descendants.count <= 320 else { return nil }
            queue.append(contentsOf: descendants.map { ($0,depth+1) })
        }
        return output
    }

    private static func tabs(_ window: AXUIElement, pid: pid_t) -> [Tab]? {
        var queue: [(AXUIElement,Int)] = [(window,0)], found: [[Tab]] = [], visited = 0
        while !queue.isEmpty {
            let (node,depth) = queue.removeFirst(); visited += 1
            guard visited <= 420, depth <= 12, belongs(node,pid: pid),
                  let role = value(node,kAXRoleAttribute) as? String else { return nil }
            if role == "AXTabGroup" {
                guard let tabList = tabControls(node,pid: pid) else { return nil }
                if !tabList.isEmpty { found.append(tabList) }
                continue
            }
            guard branches.contains(role) else { continue }
            guard depth < 12, let descendants = children(node), descendants.count <= 320 else { return nil }
            queue.append(contentsOf: descendants.map { ($0,depth+1) })
        }
        return found.count == 1 ? found.first : nil
    }

    private static func compatibleOwner(_ owner: NSRunningApplication, controller: DesktopWindowController) -> Date? {
        guard controller.trusted, controller.allows(appID), owner.bundleIdentifier == appID,
              owner.activationPolicy == .regular, !owner.isTerminated,
              owner.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return controller.incarnation(owner)
    }

    private static func readScope(owner: NSRunningApplication, launch: Date, controller: DesktopWindowController,
                                  retiredSources: [WindowState] = []) -> Scope? {
        nativeReadIssue = ""
        let pid = owner.processIdentifier
        guard compatibleOwner(owner,controller: controller) == launch,
              let all = value(root(owner),kAXWindowsAttribute) as? [AXUIElement],
              let cg = rawCG(pid:pid,onScreen:false), let visible = rawCG(pid:pid,onScreen:true) else {
            nativeReadIssue = "窗口列表或进程身份不可读"; return nil
        }
        let onscreen = Set(visible.map(\.id))
        var matchingCG = cg
        // Only after the explicitly selected source's final native tab move:
        // a previously verified source whose AX object is now absent and CG
        // surface is offscreen can leave its old CG id behind. Exclude only
        // that exact candidate from rematching, not other unknown windows.
        for retiring in retiredSources where !onscreen.contains(retiring.id) &&
            !all.contains(where:{CFEqual($0,retiring.ax)}) {
            matchingCG.removeAll { $0.id == retiring.id }
        }
        var native: [WindowInfo] = []
        for ax in all {
            guard belongs(ax,pid:pid), value(ax,kAXRoleAttribute) as? String == kAXWindowRole else {
                nativeReadIssue = "原生窗口角色/所属进程未知"; return nil
            }
            AXUIElementSetMessagingTimeout(ax,0.20)
            let minimized = (value(ax,kAXMinimizedAttribute) as? NSNumber)?.boolValue ?? false
            guard let subrole = value(ax,kAXSubroleAttribute) as? String,
                  subrole == kAXStandardWindowSubrole || (minimized && subrole == kAXDialogSubrole),
                  (value(ax,kAXModalAttribute) as? NSNumber)?.boolValue != true,
                  (value(ax,"AXSheets") as? [AXUIElement])?.isEmpty != false,
                  let title = value(ax,kAXTitleAttribute) as? String, !title.isEmpty,
                  let frame = bounds(ax) else {
                nativeReadIssue = "原生窗口类型、模态或几何不可核验"; return nil
            }
            native.append(WindowInfo(ax: ax, explicitID: (value(ax,"AXWindowNumber") as? NSNumber)?.uint32Value,
                                     title:title,frame:frame,minimized:minimized))
        }
        func agrees(_ row: CGRow,_ w: WindowInfo) -> Bool {
            if let explicit = w.explicitID { return explicit == row.id }
            // Chrome CG titles omit the stable app-name suffix that its
            // corresponding AXWindow title appends. Only this exact convention,
            // verified by the isolated native fixture, is equivalent.
            let exactTitle = row.title.map { $0 == w.title || $0 + " - Google Chrome" == w.title } ?? true
            return sameFrame(row.frame,w.frame) && exactTitle
        }
        var mapped: [UInt32:WindowState] = [:]
        for w in native {
            let candidates = matchingCG.filter { agrees($0,w) }
            guard candidates.count == 1, let row = candidates.first,
                  native.filter({ agrees(row,$0) }).count == 1, mapped[row.id] == nil else {
                nativeReadIssue = "CG/AX 双向匹配不唯一（候选 \(candidates.count)）"; return nil
            }
            guard let nativeTabs = tabs(w.ax,pid:pid), !nativeTabs.isEmpty else {
                nativeReadIssue = "真实标签控件范围不可核验"; return nil
            }
            mapped[row.id] = WindowState(id:row.id,ax:w.ax,title:w.title,frame:w.frame,minimized:w.minimized,tabs:nativeTabs)
        }
        let potential = Set(cg.filter { mapped[$0.id] != nil || !knownBacking($0,onscreen:onscreen) }.map(\.id))
        var raw: [UInt32: CGRow] = [:]
        for row in cg {
            guard raw[row.id] == nil else { nativeReadIssue = "重复 CG 标识"; return nil }
            raw[row.id] = row
        }
        guard compatibleOwner(owner,controller:controller) == launch else { nativeReadIssue="进程实例变化"; return nil }
        return Scope(windows:mapped,potentialIDs:potential,raw:raw,onscreen:onscreen,launch:launch)
    }

    private static func plan(_ selected: [DesktopWindowSnapshot], owner: NSRunningApplication,
                             controller: DesktopWindowController) -> Plan? {
        guard selected.count >= 2, selected.count <= 16,
              let launch = compatibleOwner(owner,controller:controller),
              selected.allSatisfy({ $0.app == appID && $0.pid == owner.processIdentifier &&
                  $0.launchDate == launch && !$0.minimized && $0.id != nil }),
              let scope = readScope(owner:owner,launch:launch,controller:controller) else { return nil }
        let ids = selected.compactMap(\.id)
        guard Set(ids).count == ids.count else { return nil }
        for saved in selected {
            guard let id = saved.id, let w = scope.windows[id], !w.minimized,
                  scope.onscreen.contains(id), sameFrame(saved.frame,w.frame), saved.title == w.title,
                  (value(w.ax,"AXFullScreen") as? NSNumber)?.boolValue != true else { return nil }
        }
        guard ids.dropFirst().reduce(0,{ $0 + (scope.windows[$1]?.tabs.count ?? 0) })<=budget else { return nil }
        return Plan(selected:selected,ids:ids,scope:scope)
    }

    static func preview(_ selected: [DesktopWindowSnapshot], owner: NSRunningApplication,
                        controller: DesktopWindowController) -> DesktopMergePreview {
        guard let plan = plan(selected,owner:owner,controller:controller) else {
            return DesktopMergePreview(status:.blocked,detail:"Chrome 原窗口、标签或同一进程范围无法完整核验；未操作。",scope:[])
        }
        let count = plan.sources.reduce(0) { $0 + (plan.scope.windows[$1]?.tabs.count ?? 0) }
        return DesktopMergePreview(status:.ready,detail:"仅合并所选 \(plan.ids.count) 个 Chrome 窗口（移动 \(count) 个真实标签）；执行前将逐项查验 Chrome 原生菜单是否允许目标窗口。",scope:selected)
    }
}

extension ChromeTabMergeAdapter {
    private static let moveTitles: Set<String> = [
        "Move tab to another window", "Move tab to another window…", "Move tab to another window...",
        "将标签页移至其他窗口", "将标签页移至另一个窗口", "将标签页移到另一个窗口",
        "将标签页移到其他窗口", "将标签页移动到其他窗口", "移动标签页到其他窗口",
        "将标签页移动到另一个窗口", "移动标签页到另一个窗口",
        "將分頁移至其他視窗", "將分頁移至另一個視窗", "將分頁移到其他視窗",
        "將分頁移到另一個視窗", "將分頁移動到其他視窗", "移動分頁到其他視窗"
    ]
    private struct ContextMenu {
        let root: AXUIElement
        let move: AXUIElement
    }

    private static func isContextMenu(_ candidate: AXUIElement, pid: pid_t) -> Bool {
        // Never accept the normal app menu bar or any menu from a different
        // app. Context-origin evidence also requires a fresh AXShowMenu call.
        var current = candidate
        for _ in 0..<14 {
            guard belongs(current,pid:pid) else { return false }
            let role = value(current,kAXRoleAttribute) as? String
            if role == kAXMenuBarRole || role == kAXMenuBarItemRole { return false }
            if role == kAXApplicationRole { return true }
            guard let parent = element(value(current,kAXParentAttribute)),
                  !CFEqual(parent,current) else { return true }
            current = parent
        }
        return false
    }

    /// Chrome/AppKit can vend a context menu through focused-element ancestry,
    /// the selected tab/window subtree, or the application's transient native
    /// child list. Don't touch the normal menu bar or content trees.
    private static func contextMenus(owner: NSRunningApplication, source: WindowState, tab: Tab) -> [ContextMenu] {
        let pid = owner.processIdentifier, app = root(owner)
        var queue: [(AXUIElement,Int)] = [(tab.ax,0),(source.ax,0)]
        if var focus = element(value(app,kAXFocusedUIElementAttribute)) {
            for _ in 0..<14 {
                guard belongs(focus,pid:pid) else { break }
                let role = value(focus,kAXRoleAttribute) as? String
                if role == kAXMenuRole || role == kAXMenuItemRole { queue.append((focus,0)) }
                guard let p = element(value(focus,kAXParentAttribute)), !CFEqual(p,focus) else { break }
                focus = p
            }
        }
        // Only transient native menu/popup roots belonging to the selected PID;
        // other ordinary windows aren't crawled searching for a menu.
        for node in (children(app) ?? []).prefix(80) {
            guard belongs(node,pid:pid) else { continue }
            let role = value(node,kAXRoleAttribute) as? String
            if role == kAXMenuRole || role == kAXMenuItemRole || role == kAXWindowRole {
                queue.append((node,0))
            }
        }
        var seen: [AXUIElement] = [], result: [ContextMenu] = []
        while !queue.isEmpty, seen.count < 350 {
            let (node, depth) = queue.removeFirst()
            guard belongs(node,pid:pid), !seen.contains(where:{CFEqual($0,node)}) else { continue }
            seen.append(node)
            guard let role = value(node,kAXRoleAttribute) as? String else { continue }
            if role == kAXMenuRole, isContextMenu(node,pid:pid) {
                let items = (children(node) ?? []).filter {
                    belongs($0,pid:pid) && value($0,kAXRoleAttribute) as? String == kAXMenuItemRole &&
                        (value($0,kAXTitleAttribute) as? String).map(moveTitles.contains) == true
                }
                if items.count == 1 { result.append(ContextMenu(root:node,move:items[0])) }
                continue
            }
            if role == kAXMenuBarRole || role == kAXMenuBarItemRole || depth >= 12 { continue }
            if branches.contains(role) || role == kAXMenuItemRole || CFEqual(node,tab.ax) {
                // The selected tab can own its context menu without being a
                // structural group. Don't follow other radio-button contents.
                if let descendants = children(node), descendants.count <= 320 {
                    queue.append(contentsOf:descendants.map{($0,depth+1)})
                }
            }
        }
        return result
    }

    private static func pause(_ ns: UInt64 = 75_000_000) async { try? await Task.sleep(nanoseconds:ns) }

    /// Native context menus require this exact browser window to own focus,
    /// especially after a previous tab move gives the destination focus. Raise
    /// only an explicitly selected source, then re-read its window and tabs.
    private static func focusSource(_ sourceID: UInt32, baseline: Scope, selected: Set<UInt32>,
                                    owner: NSRunningApplication,
                                    controller: DesktopWindowController,
                                    retiredSources: [WindowState] = []) async -> Scope? {
        guard selected.contains(sourceID), let source = baseline.windows[sourceID],
              compatibleOwner(owner,controller:controller) == baseline.launch else { return nil }
        let pid = owner.processIdentifier
        func focused(_ scope: Scope) -> Bool {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let actual = scope.windows[sourceID] else { return false }
            let application = root(owner)
            if let focus = element(value(application,kAXFocusedWindowAttribute)), CFEqual(focus,actual.ax) { return true }
            // Chrome can retain the prior AXFocusedWindow after the native
            // move. A same-PID foreground owner and exact foremost CG source
            // are independent evidence; AXShowMenu will address a freshly
            // resolved exact tab element, never a global coordinate/key.
            return rawCG(pid:pid,onScreen:true)?.first(where: { scope.windows[$0.id] != nil })?.id == sourceID
        }
        if focused(baseline) { return baseline }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { _ = owner.activate() }
        guard compatibleOwner(owner,controller:controller) == baseline.launch,
              belongs(source.ax,pid:pid) else { return nil }
        _ = AXUIElementPerformAction(source.ax,kAXRaiseAction as CFString)
        await pause(300_000_000)
        for _ in 0..<10 {
            await pause(100_000_000)
            if let fresh = readScope(owner:owner,launch:baseline.launch,controller:controller,retiredSources:retiredSources),
               intact(baseline,fresh,selected:selected,retiredIDs:Set(retiredSources.map(\.id))), focused(fresh) { return fresh }
        }
        return nil
    }

    private static func waitIntactScope(_ baseline: Scope, selected: Set<UInt32>,
                                        owner: NSRunningApplication, controller: DesktopWindowController,
                                        retiredSources: [WindowState] = [], attempts: Int = 12) async -> Scope? {
        let retired = Set(retiredSources.map(\.id))
        for _ in 0..<attempts {
            if let fresh = readScope(owner:owner,launch:baseline.launch,controller:controller,retiredSources:retiredSources),
               intact(baseline,fresh,selected:selected,retiredIDs:retired) { return fresh }
            await pause(120_000_000)
        }
        return nil
    }
    private static func showMenu(owner: NSRunningApplication, source: WindowState, tab: Tab,
                                 controller: DesktopWindowController, baseline: Scope, selected: Set<UInt32>,
                                 retiredSources: [WindowState] = []) async -> ContextMenu? {
        nativeMenuIssue = ""
        let launch = baseline.launch, pid = owner.processIdentifier
        guard let index = source.tabs.firstIndex(where:{CFEqual($0.ax,tab.ax)}) else {
            nativeMenuIssue = "原标签身份失效"; return nil
        }
        for attempt in 0..<3 {
            guard compatibleOwner(owner,controller:controller) == launch,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let captured = await waitIntactScope(baseline,selected:selected,owner:owner,controller:controller,
                                                       retiredSources:retiredSources),
                  let current = captured.windows[source.id], current.tabs.indices.contains(index),
                  current.tabs[index].label == tab.label,
                  contextMenus(owner:owner,source:current,tab:current.tabs[index]).isEmpty else {
                nativeMenuIssue = "菜单前来源/范围变化或仍有上下文菜单"; return nil
            }
            // Native Chrome's menu action is timing-sensitive after a previous
            // menu/clipboard focus change. Explicitly raise the same selected
            // source (no other window), then reacquire the exact tab control.
            _ = AXUIElementPerformAction(current.ax,kAXRaiseAction as CFString)
            await pause(300_000_000)
            guard let fresh = await waitIntactScope(baseline,selected:selected,owner:owner,controller:controller,
                                                    retiredSources:retiredSources),
                  let focusedSource = fresh.windows[source.id], focusedSource.tabs.indices.contains(index),
                  let front = rawCG(pid:pid,onScreen:true)?.first(where:{fresh.windows[$0.id] != nil}),
                  front.id == source.id,
                  focusedSource.tabs[index].label == tab.label else {
                nativeMenuIssue = "提升原源窗口后无法准确核验"; return nil
            }
            let actualTab = focusedSource.tabs[index]
            guard belongs(actualTab.ax,pid:pid), actions(actualTab.ax).contains("AXShowMenu"),
                  contextMenus(owner:owner,source:focusedSource,tab:actualTab).isEmpty else {
                nativeMenuIssue = "新标签动作或菜单起始状态无法核验"; return nil
            }
            AXUIElementSetMessagingTimeout(actualTab.ax,0.30)
            let response = AXUIElementPerformAction(actualTab.ax,"AXShowMenu" as CFString)
            guard response == .success || response == .cannotComplete else {
                nativeMenuIssue = "AXShowMenu状态 \(response.rawValue)"; return nil
            }
            await pause(400_000_000)
            for _ in 0..<8 {
                let menus = contextMenus(owner:owner,source:focusedSource,tab:actualTab)
                if menus.count == 1 { return menus[0] }
                if menus.count > 1 {
                    nativeMenuIssue = "AXShowMenu状态 \(response.rawValue)，发现 \(menus.count) 个候选"; return nil
                }
                await pause()
            }
            // No menu was exposed and no menu item was invoked. A bounded
            // repeat is safe only after the exact window/tab scope is fresh
            // and the previous context is absent (the next loop checks both).
            nativeMenuIssue = "AXShowMenu状态 \(response.rawValue)，上下文菜单数 0（尝试 \(attempt+1)）"
            await pause(300_000_000)
        }
        return nil
    }

    private static func submenu(_ item: AXUIElement, owner: NSRunningApplication) -> AXUIElement? {
        let menus = (children(item) ?? []).filter {
            belongs($0,pid:owner.processIdentifier) && value($0,kAXRoleAttribute) as? String == kAXMenuRole
        }
        return menus.count == 1 ? menus[0] : nil
    }

    private static func aliases(_ window: WindowState) -> Set<String> {
        // Real Chrome's destination menu titles are the active tab title
        // followed by the number of other tabs. Use that exact observed
        // native name/count; never fuzzy-match an index, substring, profile
        // name, or a truncated label. Even duplicate active titles with
        // differing counts can be proven unique by their full menu labels.
        guard let active = window.activeLabel, !active.isEmpty else { return [] }
        let count = window.tabs.count - 1
        guard count > 0 else { return [active] }
        let tabWord = count == 1 ? "tab" : "tabs"
        return [
            "\(active) 及另外 \(count) 个标签页",
            "\(active) 及另外 \(count) 個分頁",
            "\(active) 和另外 \(count) 個分頁",
            "\(active) and \(count) other \(tabWord)",
            "\(active) and \(count) more \(tabWord)"
        ]
    }

    private static func targetItem(_ context: ContextMenu, scope: Scope, destination: UInt32,
                                   owner: NSRunningApplication,
                                   controller: DesktopWindowController) async -> AXUIElement? {
        guard compatibleOwner(owner,controller:controller) == scope.launch,
              belongs(context.move,pid:owner.processIdentifier),
              (value(context.move,kAXEnabledAttribute) as? NSNumber)?.boolValue == true,
              let destinationWindow = scope.windows[destination] else { return nil }
        guard scope.windows.values.allSatisfy({ !aliases($0).isEmpty }) else { return nil }
        let acceptable = aliases(destinationWindow).filter { alias in
            !scope.windows.values.contains { $0.id != destination && aliases($0).contains(alias) }
        }
        guard !acceptable.isEmpty else { return nil }
        guard let menu = submenu(context.move,owner:owner) else { return nil }
        func matches() -> [AXUIElement] {
            let entries = children(menu) ?? []
            return entries.filter {
                belongs($0,pid:owner.processIdentifier) && value($0,kAXRoleAttribute) as? String == kAXMenuItemRole &&
                    (value($0,kAXTitleAttribute) as? String).map(acceptable.contains) == true &&
                    (value($0,kAXEnabledAttribute) as? NSNumber)?.boolValue == true &&
                    actions($0).contains(kAXPressAction) && (children($0) ?? []).isEmpty
            }
        }
        // Real Chrome exposes the complete submenu without pressing its
        // parent. Wait only for native AX children to settle, and never invoke
        // the submenu parent when the desired destination is absent.
        for _ in 0..<5 {
            let found = matches()
            if found.count == 1 { return found[0] }
            if found.count > 1 { return nil }
            await pause()
        }
        return nil
    }

    /// Close only the specific transient native context menu, using its
    /// advertised AXCancel. No synthetic key presses or global clicks.
    private static func dismiss(_ context: ContextMenu, owner: NSRunningApplication, source: WindowState,
                                tab: Tab, controller: DesktopWindowController, launch: Date) async -> Bool {
        for _ in 0..<3 {
            guard compatibleOwner(owner,controller:controller) == launch else { return false }
            let current = contextMenus(owner:owner,source:source,tab:tab)
            if current.isEmpty {
                await pause(300_000_000)
                return contextMenus(owner:owner,source:source,tab:tab).isEmpty
            }
            guard current.count == 1, CFEqual(current[0].root,context.root) else { return false }
            let nodes = [context.root, submenu(context.move,owner:owner)].compactMap { $0 }
            guard let cancel = nodes.first(where:{ belongs($0,pid:owner.processIdentifier) && actions($0).contains("AXCancel") }) else { return false }
            let result = AXUIElementPerformAction(cancel,"AXCancel" as CFString)
            guard result == .success || result == .cannotComplete else { return false }
            await pause(300_000_000)
        }
        return contextMenus(owner:owner,source:source,tab:tab).isEmpty
    }

    private static func equal(_ lhs: WindowState,_ rhs: WindowState, strictTitle: Bool = true,
                              ordered: Bool = false) -> Bool {
        lhs.id == rhs.id && lhs.minimized == rhs.minimized && sameFrame(lhs.frame,rhs.frame,tolerance:4) &&
            (!strictTitle || lhs.title == rhs.title) &&
            (ordered ? lhs.tabs.map(\.label) == rhs.tabs.map(\.label) : lhs.labels == rhs.labels)
    }
    private static func intact(_ before: Scope,_ now: Scope, selected: Set<UInt32>,
                               retiredIDs: Set<UInt32> = []) -> Bool {
        guard before.launch == now.launch, Set(before.windows.keys) == Set(now.windows.keys),
              now.potentialIDs.subtracting(before.potentialIDs).isEmpty,
              before.potentialIDs.subtracting(now.potentialIDs).isSubset(of:retiredIDs),
              now.onscreen.isDisjoint(with:retiredIDs) else { return false }
        return before.windows.allSatisfy { (id, original) in
            guard let fresh = now.windows[id] else { return false }
            return equal(original,fresh,strictTitle:!selected.contains(id),ordered:true)
        }
    }
    /// Only unmapped, untitled, offscreen nonordinary surfaces geometrically
    /// tied to the selected source/destination are eligible for backing-row
    /// churn. Other raw IDs and every actual AX window must remain unchanged.
    private static func selectedBacking(_ id: UInt32, in scope: Scope, anchors: [CGRect]) -> Bool {
        guard scope.windows[id] == nil, !scope.onscreen.contains(id),
              let row = scope.raw[id], row.title == nil else { return false }
        let nonordinary = row.layer > 0 || row.frame.width <= 1 || row.frame.height <= 1 ||
            (row.frame.width < 100 || row.frame.height < 80)
        guard nonordinary else { return false }
        return anchors.contains { $0.insetBy(dx:-2,dy:-2).contains(row.frame.origin) &&
            $0.insetBy(dx:-2,dy:-2).contains(CGPoint(x:row.frame.maxX,y:row.frame.maxY)) }
    }
    private static func verifiesMove(_ before: Scope,_ after: Scope, source: UInt32,
                                     destination: UInt32, label: String, retiredIDs: Set<UInt32> = []) -> Bool {
        nativeVerifyIssue = ""
        guard before.launch == after.launch,
              let sourceBefore = before.windows[source], let destBefore = before.windows[destination],
              let destAfter = after.windows[destination] else { nativeVerifyIssue="原目标身份不可核验"; return false }
        guard !destAfter.minimized, sameFrame(destBefore.frame,destAfter.frame,tolerance:4),
              destAfter.labels == (destBefore.labels+[label]).sorted(),
              let index = sourceBefore.labels.firstIndex(of:label) else {
            nativeVerifyIssue="目标标签增量或几何不一致"; return false
        }
        var sourceLabels = sourceBefore.labels
        sourceLabels.remove(at:index)
        var expectedWindows = Set(before.windows.keys)
        if sourceLabels.isEmpty {
            expectedWindows.remove(source)
            guard after.windows[source] == nil, !after.onscreen.contains(source) else {
                nativeVerifyIssue="空源窗口仍可见或仍存在"; return false
            }
        } else {
            guard let sourceAfter = after.windows[source], sourceAfter.labels == sourceLabels,
                  sourceAfter.minimized == sourceBefore.minimized,
                  sameFrame(sourceAfter.frame,sourceBefore.frame,tolerance:4) else {
                nativeVerifyIssue="源标签减量或几何不一致"; return false
            }
        }
        guard Set(after.windows.keys) == expectedWindows else { nativeVerifyIssue="真实 AX 窗口范围变化"; return false }
        let allowedRemoved: Set<UInt32> = retiredIDs.union(sourceLabels.isEmpty ? [source] : [])
        guard after.onscreen.isDisjoint(with:retiredIDs) else { nativeVerifyIssue="已结束原源窗口重新可见"; return false }
        let anchors = [sourceBefore.frame,destBefore.frame]
        let added = after.potentialIDs.subtracting(before.potentialIDs)
        let removed = before.potentialIDs.subtracting(after.potentialIDs).subtracting(allowedRemoved)
        // After a full-screen source loses its last tab, Chrome can retire
        // its two old full-width, off-screen toolbar surfaces together. Both
        // must have the observed geometry and neither can be an AX window.
        let toolbarRows = removed.compactMap { id -> CGRow? in
            guard before.windows[id] == nil, !before.onscreen.contains(id),
                  let r = before.raw[id], r.layer == 0, r.title == nil else { return nil }
            return r
        }.sorted { $0.frame.minY < $1.frame.minY }
        let retiredToolbar = sourceLabels.isEmpty && added.isEmpty && removed.count == 2 &&
            toolbarRows.count == 2 && NSScreen.screens.contains { display in
                guard let primary = NSScreen.screens.first else { return false }
                let f = display.frame, y = primary.frame.maxY - f.maxY
                return sameFrame(toolbarRows[0].frame, CGRect(x:f.minX,y:y,width:f.width,height:41), tolerance:0.5)
                    && sameFrame(toolbarRows[1].frame, CGRect(x:f.minX,y:y+41,width:f.width,height:46), tolerance:0.5)
            }
        guard added.allSatisfy({ selectedBacking($0,in:after,anchors:anchors) }),
              retiredToolbar || removed.allSatisfy({ selectedBacking($0,in:before,anchors:anchors) }) else {
            nativeVerifyIssue="非已知源窗背板 CG 范围变化（+\(added.count)/-\(removed.count)）"; return false
        }
        guard before.windows.allSatisfy({ (id,original) in
            if id == source || id == destination { return true }
            guard let actual = after.windows[id] else { return false }
            return equal(original,actual,ordered:true)
        }) else { nativeVerifyIssue="未选窗口或标签不一致"; return false }
        return true
    }

    private static func failure(_ count: Int,_ detail: String) -> DesktopWindowResponse {
        DesktopWindowResponse(false,count == 0 ? detail : "已独立核验移动 \(count) 个标签；\(detail) 不再移动剩余标签。")
    }

    static func merge(_ selected: [DesktopWindowSnapshot], owner: NSRunningApplication,
                      controller: DesktopWindowController) async -> DesktopWindowResponse {
        guard let plan = plan(selected,owner:owner,controller:controller) else {
            return failure(0,"原选中窗口或 Chrome 标签结构无法完整核验；未移动。")
        }
        let launch = plan.scope.launch, chosen = Set(plan.ids)
        guard !owner.isHidden else { return failure(0,"Chrome 当前隐藏，无法核验选中窗口菜单；未移动。") }
        // Preflight an exact tab in EVERY selected source window, before the
        // first actual move. Chrome filters destination windows by the source
        // window's profile/private compatibility. Each individual tab's menu
        // is checked again immediately before its actual native action.
        for sourceID in plan.sources {
            guard let original = plan.scope.windows[sourceID] else { return failure(0,"源窗口已失效；未移动。") }
            for index in original.tabs.indices.prefix(1) {
                guard let captured = readScope(owner:owner,launch:launch,controller:controller),
                      intact(plan.scope,captured,selected:chosen),
                      let now = await focusSource(sourceID,baseline:captured,selected:chosen,owner:owner,controller:controller),
                      let source = now.windows[sourceID], source.tabs.indices.contains(index) else {
                    return failure(0,"预检时原窗口或标签已变化，或无法安全聚焦选中源窗口；未移动。")
                }
                let tab = source.tabs[index]
                guard let menu = await showMenu(owner:owner,source:source,tab:tab,controller:controller,baseline:now,selected:chosen) else {
                    return failure(0,"无法定位该标签新打开的原生菜单（\(nativeMenuIssue)）；未移动。")
                }
                let target = await targetItem(menu,scope:now,destination:plan.destination,owner:owner,controller:controller)
                let dismissed = await dismiss(menu,owner:owner,source:source,tab:tab,controller:controller,launch:launch)
                guard target != nil, dismissed else {
                    return failure(0,dismissed ? "Chrome 未允许这个标签移入唯一原目标窗口（可能为不同用户配置或私密分组）；未移动。" :
                                    "无法安全关闭预检原生菜单；未移动，请手动结束菜单。")
                }
            }
        }
        guard var state = readScope(owner:owner,launch:launch,controller:controller),
              intact(plan.scope,state,selected:chosen) else { return failure(0,"预检后窗口或标签发生变化；未移动。") }

        var moved = 0
        var retiredSources: [WindowState] = []
        for sourceID in plan.sources {
            while let previous = state.windows[sourceID] {
                let retiredIDs = Set(retiredSources.map(\.id))
                guard let captured = await waitIntactScope(state,selected:chosen,owner:owner,controller:controller,
                                                            retiredSources:retiredSources),
                      let fresh = await focusSource(sourceID,baseline:captured,selected:chosen,owner:owner,controller:controller,
                                                    retiredSources:retiredSources),
                      let source = fresh.windows[sourceID], let tab = source.tabs.first else {
                    return failure(moved,"窗口或标签在执行前发生变化，或无法安全聚焦选中源窗口；")
                }
                state = fresh
                guard let menu = await showMenu(owner:owner,source:source,tab:tab,controller:controller,baseline:fresh,selected:chosen,retiredSources:retiredSources) else {
                    return failure(moved,"无法打开下一标签的原生菜单（\(nativeMenuIssue)）；")
                }
                guard let item = await targetItem(menu,scope:fresh,destination:plan.destination,owner:owner,controller:controller),
                      compatibleOwner(owner,controller:controller) == launch else {
                    _ = await dismiss(menu,owner:owner,source:source,tab:tab,controller:controller,launch:launch)
                    return failure(moved,"Chrome 的原生目标菜单不再唯一或兼容；")
                }
                let result = AXUIElementPerformAction(item,kAXPressAction as CFString)
                guard result == .success || result == .cannotComplete else {
                    _ = await dismiss(menu,owner:owner,source:source,tab:tab,controller:controller,launch:launch)
                    return failure(moved,"原生移动请求被拒绝；")
                }
                var verified: Scope?
                var issue = ""
                let finalTab = source.tabs.count == 1
                let deadline = Date().addingTimeInterval(finalTab ? 10 : 5)
                repeat {
                    if let next = readScope(owner:owner,launch:launch,controller:controller,
                                            retiredSources:retiredSources + (finalTab ? [source] : [])) {
                        if verifiesMove(fresh,next,source:sourceID,destination:plan.destination,label:tab.label,retiredIDs:retiredIDs) {
                            verified = next; break
                        }
                        issue = nativeVerifyIssue
                    } else { issue = nativeReadIssue }
                    await pause(120_000_000)
                } while Date() < deadline
                guard let after = verified else {
                    return failure(moved,"下一次原生移动后未能完整核验源、目标及未选窗口（\(issue)）；")
                }
                moved += 1; state = after
                if finalTab { retiredSources.append(source) }
                guard await dismiss(menu,owner:owner,source:source,tab:tab,controller:controller,launch:launch) else {
                    return failure(moved,"无法独立确认上一次原生菜单退出；")
                }
                // A resolved move must always shrink this exact source.
                if previous.tabs.count == 1 { break }
            }
        }
        guard let destination = state.windows[plan.destination],
              plan.sources.allSatisfy({ state.windows[$0] == nil }) else {
            return failure(moved,"未能确认所有选中源窗口自然关闭；")
        }
        let saved = plan.selected[0]
        let updated = DesktopWindowSnapshot(id:destination.id,pid:saved.pid,launchDate:launch,app:saved.app,
            appName:saved.appName,title:destination.title,appURL:saved.appURL,documentURL:nil,
            frame:destination.frame,minimized:destination.minimized)
        return DesktopWindowResponse(true,"已核验 Chrome 原生合并：仅移动所选窗口的 \(moved) 个标签，未选窗口及标签均保留。",window:updated)
    }
}
