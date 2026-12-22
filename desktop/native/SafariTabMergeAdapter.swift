import AppKit
import ApplicationServices
import CoreGraphics

/// Safari native Merge All Windows. This release only executes the fully
/// verified, explicitly selected whole ordinary/default Safari window scope.
/// Subset drag was not reliably verified in live testing and is not shipped.
/// Only ordinary native tab labels and pinned opaque control identity/count
/// are inspected; no URLs, page content, pinned labels, or close actions.
@MainActor
enum SafariTabMergeAdapter {
    private static let safari = "com.apple.Safari"
    // Fixed diagnostic codes only; never include browser labels, IDs or tab contents.
    private static var failureReason = "未核验"
    private static func unavailable<T>(_ reason:String)->T? {failureReason=reason;return nil}
    private struct Tab {
        let element: AXUIElement
        let title: String
    }
    private struct Pin {
        let element: AXUIElement
        let signature: String
        let stableID: String?
    }
    private struct BrowserWindow {
        let snapshot: DesktopWindowSnapshot
        let element: AXUIElement
        let tabs: [Tab]
        let pins: [Pin]
        let namespace: String?
        let nativeUUID: UUID
        var id: UInt32 { snapshot.id! }
        var inventory: [String] { tabs.map(\.title) }
    }
    private struct Plan {
        let all: [BrowserWindow]
        let selected: [BrowserWindow]
        let incarnation: Date
        let owner: NSRunningApplication
        var destination: BrowserWindow { selected[0] }
    }

    private static func value(_ element: AXUIElement,_ name: String)->CFTypeRef? {
        var result:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,name as CFString,&result) == .success else{return nil}
        return result
    }
    private static func text(_ element: AXUIElement,_ name:String)->String? {
        (value(element,name) as? String).flatMap{$0.isEmpty ? nil:$0}
    }
    private static func bool(_ element:AXUIElement,_ name:String)->Bool? { (value(element,name) as? NSNumber)?.boolValue }
    private static func children(_ element:AXUIElement)->[AXUIElement]? {
        var raw:CFTypeRef?
        let status=AXUIElementCopyAttributeValue(element,kAXChildrenAttribute as CFString,&raw)
        if status == .noValue || status == .attributeUnsupported{return []}
        guard status == .success else{return nil}
        return raw as? [AXUIElement]
    }
    private static func role(_ e:AXUIElement)->String {text(e,kAXRoleAttribute) ?? ""}
    private static func actions(_ e:AXUIElement)->Set<String> {
        var names:CFArray?
        guard AXUIElementCopyActionNames(e,&names) == .success else{return []}
        return Set(names as? [String] ?? [])
    }
    private static func belongs(_ e:AXUIElement,_ pid:pid_t)->Bool {var actual:pid_t=0;return AXUIElementGetPid(e,&actual) == .success && actual==pid}
    private static func rect(_ e:AXUIElement)->CGRect? {
        guard let p=value(e,kAXPositionAttribute),let s=value(e,kAXSizeAttribute),
              CFGetTypeID(p)==AXValueGetTypeID(),CFGetTypeID(s)==AXValueGetTypeID() else{return nil}
        var point=CGPoint.zero,size=CGSize.zero
        guard AXValueGetValue(unsafeBitCast(p,to:AXValue.self),.cgPoint,&point),
              AXValueGetValue(unsafeBitCast(s,to:AXValue.self),.cgSize,&size),
              point.x.isFinite,point.y.isFinite,size.width.isFinite,size.height.isFinite,size.width>0,size.height>0 else{return nil}
        return CGRect(origin:point,size:size)
    }
    private static func sameRect(_ a:CGRect,_ b:CGRect,t:CGFloat=3)->Bool {
        abs(a.minX-b.minX)<=t && abs(a.minY-b.minY)<=t && abs(a.width-b.width)<=t && abs(a.height-b.height)<=t
    }
    private static func sameIdentity(_ a:DesktopWindowSnapshot,_ b:DesktopWindowSnapshot)->Bool {
        a.id != nil && a.id==b.id && a.pid==b.pid && a.app==b.app && a.launchDate != nil && a.launchDate==b.launchDate
    }
    private static func rawRows(_ pid:pid_t,onscreen:Bool=false)->[[String:Any]]? {
        let options:CGWindowListOption=onscreen ? [.optionOnScreenOnly,.excludeDesktopElements]:[.optionAll,.excludeDesktopElements]
        return (CGWindowListCopyWindowInfo(options,kCGNullWindowID) as? [[String:Any]])?.filter{
            ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value==pid && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue==0
        }
    }
    private static func exactCG(_ window:DesktopWindowSnapshot,_ rows:[[String:Any]])->Bool {
        guard let id=window.id,let row=rows.first(where:{($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value==id}),
              let raw=row[kCGWindowBounds as String] as? [String:Any],let frame=CGRect(dictionaryRepresentation:raw as CFDictionary) else{return false}
        return sameRect(frame,window.frame,t:5)
    }
    private static func knownBacking(_ row:[String:Any])->Bool {
        guard (row[kCGWindowName as String] as? String)?.isEmpty != false,
              let raw=row[kCGWindowBounds as String] as? [String:Any],
              let frame=CGRect(dictionaryRepresentation:raw as CFDictionary) else{return false}
        if ((row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)<0.01{return true}
        guard frame.height>=20,frame.height<=34,let main=NSScreen.screens.first else{return false}
        return NSScreen.screens.contains { screen in
            let f=screen.frame,top=main.frame.maxY-f.maxY
            return abs(frame.width-f.width)<=2 && abs(frame.minX-f.minX)<=2 && abs(frame.minY-top)<=4
        }
    }
    private static func tabRole(_ e:AXUIElement)->Bool {
        ["AXRadioButton","AXTab","AXTabButton"].contains(role(e)) || text(e,kAXSubroleAttribute)=="AXTabButton"
    }

    private struct NativeIdentifier {
        let base:String
        let fields:[String:String]
    }
    private static func nativeIdentifier(_ element:AXUIElement)->NativeIdentifier? {
        guard let raw=text(element,"AXIdentifier"),let q=raw.firstIndex(of:"?"),
              let parts=URLComponents(string:raw[q...].description)?.queryItems else{return nil}
        var fields:[String:String]=[:]
        for item in parts {
            guard fields[item.name]==nil else{return nil}
            fields[item.name]=item.value ?? ""
        }
        return NativeIdentifier(base:String(raw[..<q]),fields:fields)
    }
    /// Inspect chrome only. The actual, observed Safari accessibility identifiers
    /// distinguish ordinary windows, default tab groups, and genuine native tabs.
    /// Never traverse AXWebArea, page scroll trees, form fields or pinned tab contents.
    private struct Chrome {
        var tabGroups:[AXUIElement]=[]
        var defaultGroups=0
        var profileMarker=false
        var prohibited=false
    }
    private static func chrome(_ window:AXUIElement)->Chrome? {
        var result=Chrome(),queue:[(AXUIElement,Int)]=[(window,0)],visited=0
        let branches:Set<String>=["AXWindow","AXGroup","AXSplitGroup","AXToolbar","AXRadioGroup","AXTabBar","AXTabGroup","AXOpaqueProviderGroup"]
        while !queue.isEmpty,visited<160 {
            let (e,depth)=queue.removeFirst();visited+=1
            let r=role(e)
            if r=="AXWebArea"||r=="AXScrollArea"||r=="AXTextField"||tabRole(e){continue}
            let ident=nativeIdentifier(e),raw=text(e,"AXIdentifier") ?? "",desc=text(e,kAXDescriptionAttribute) ?? ""
            if bool(e,"AXPrivateBrowsing")==true || bool(e,"AXIsPrivate")==true {result.prohibited=true}
            let marker=(raw+" "+desc).lowercased()
            if marker.contains("private browsing")||marker.contains("privatebrowsing")||desc.contains("无痕浏览")||desc.contains("私密浏览")||desc.contains("私密瀏覽"){result.prohibited=true}
            // Nondefault tab groups and profile switchers are deliberately unsupported.
            // A generic toolbar marker is not accepted as a guessed profile identity.
            if ident?.base=="TabGroupPickerButton" {
                if ident?.fields["TabGroup"]=="" {result.defaultGroups+=1}
                else {result.prohibited=true}
            }
            if marker.contains("profile")||marker.contains("个人资料")||marker.contains("描述文件")||marker.contains("設定檔"){
                result.profileMarker=true
            }
            if ident?.base=="TabBar",["AXOpaqueProviderGroup","AXTabGroup","AXTabBar"].contains(r),
               ident?.fields["isSeparate"]=="false" || ident?.fields["isSeparate"]=="true" {
                result.tabGroups.append(e);continue
            }
            guard depth<6,branches.contains(r) else{continue}
            guard let next=children(e),next.count<=120 else{return nil}
            queue.append(contentsOf:next.map{($0,depth+1)})
        }
        guard queue.isEmpty else{return nil}
        return result
    }
    private static func defaultProfileMenu(_ owner:NSRunningApplication)->Bool {
        // The standard File menu must expose exactly one generic New Window command,
        // without profile variants or a profile submenu. Combined with the chrome
        // marker check and explicit default TabGroup/IsSecure identity this positively
        // establishes the default non-profile-specific browser scope.
        let app=AXUIElementCreateApplication(owner.processIdentifier)
        guard let bar=axElement(value(app,kAXMenuBarAttribute)),let headings=children(bar) else{return false}
        let file=headings.filter{["File","文件","檔案"].contains(text($0,kAXTitleAttribute) ?? "")}
        guard file.count==1,let menus=children(file[0]),let menu=menus.first(where:{role($0)==kAXMenuRole}),let items=children(menu) else{return false}
        let generic:Set<String>=["New Window","新建窗口","新增視窗","新建視窗"]
        let privateTitles:Set<String>=["New Private Window","新建无痕浏览窗口","新建私人浏览窗口","新建私密浏览窗口","新增私密瀏覽視窗","新建私密瀏覽視窗","新建无痕窗口","新建隐私浏览窗口"]
        var sawGeneric=0
        for item in items {
            guard role(item)==kAXMenuItemRole else{continue}
            let title=text(item,kAXTitleAttribute) ?? ""
            if generic.contains(title) {
                sawGeneric+=1
                if (children(item) ?? []).contains(where:{role($0)==kAXMenuRole}) {return false}
                continue
            }
            if privateTitles.contains(title){continue}
            let lower=title.lowercased()
            if lower.contains("profile")||title.contains("个人资料")||title.contains("描述文件")||title.contains("設定檔"){return false}
            // Profile-specific window variants necessarily include a window label;
            // reject unfamiliar New … Window menu titles rather than inferring.
            if lower.hasPrefix("new ")&&lower.contains("window"){return false}
            if (title.hasPrefix("新建")||title.hasPrefix("新增"))&&(title.contains("窗口")||title.contains("視窗")){return false}
        }
        return sawGeneric==1
    }
    private static func namespace(_ c:Chrome,ordinary:Bool,defaultProfile:Bool)->String? {
        guard ordinary,defaultProfile,!c.prohibited,!c.profileMarker,c.defaultGroups==1 else{return nil}
        return "default-Safari-profile/ungrouped"
    }

    private static func tabs(_ bar:AXUIElement)->(ordinary:[Tab],pinned:[Pin])? {
        guard let controls=children(bar),!controls.isEmpty,controls.count<=120 else{return nil}
        var regular:[Tab]=[],pinned:[Pin]=[]
        for control in controls {
            guard tabRole(control),let ident=nativeIdentifier(control),ident.base=="TabBarTab",
                  ident.fields["isCluster"]=="false",ident.fields["clusterID"]=="",
                  let isPinned=ident.fields["isPinned"],["true","false"].contains(isPinned) else{return nil}
            if isPinned=="true" {
                // Shared global pinned controls are immutable inputs. Do not read AXTitle,
                // AXDescription, URL or content of any pinned tab, even temporarily.
                let stable=ident.fields["UUID"] ?? ident.fields["TabID"] ?? ident.fields["tabID"]
                pinned.append(Pin(element:control,signature:"pinned/ordinary",stableID:stable))
            } else {
                guard let title=text(control,kAXTitleAttribute) ?? text(control,kAXDescriptionAttribute),title.count<=500 else{return nil}
                regular.append(Tab(element:control,title:title))
            }
        }
        // Safari's AX tab bar description states ordinary and pinned counts; the
        // actual child count must match both. Only recognized native count syntax.
        guard let description=text(bar,kAXDescriptionAttribute),
              let counts=barCounts(description),counts.ordinary==regular.count,counts.pinned==pinned.count else{return nil}
        return (regular,pinned)
    }
    private static func barCounts(_ description:String)->(ordinary:Int,pinned:Int)? {
        let patterns:[(String,String)]=[
            (#"([0-9]+)\s+(?:tab|tabs)(?![a-z])"#,#"([0-9]+)\s+pinned\s+(?:tab|tabs)(?![a-z])"#),
            (#"([0-9]+)\s*个标签页"#,#"([0-9]+)\s*个固定的?标签页"#),
            (#"([0-9]+)\s*個標籤頁"#,#"([0-9]+)\s*個固定的?標籤頁"#),
            (#"([0-9]+)\s*個標籤"#,#"([0-9]+)\s*個固定的?標籤"#)
        ]
        func number(_ pattern:String)->Int? {
            guard let re=try? NSRegularExpression(pattern:pattern,options:.caseInsensitive),
                  let match=re.firstMatch(in:description,range:NSRange(description.startIndex...,in:description)),
                  let range=Range(match.range(at:1),in:description) else{return nil}
            return Int(description[range])
        }
        for (regular,pins) in patterns {
            if let ordinary=number(regular){return (ordinary,number(pins) ?? 0)}
            if let pinned=number(pins){return (0,pinned)}
        }
        return nil
    }
    private static func samePins(_ a:[Pin],_ b:[Pin],withinWindow:Bool)->Bool {
        guard a.count==b.count else{return false}
        return zip(a,b).allSatisfy { first,second in
            guard first.signature==second.signature else{return false}
            if let x=first.stableID,let y=second.stableID{return x==y}
            // Across windows pins are shared by the same positively verified browser
            // profile; verify their structural baseline. Within a window require the
            // original control itself unless Safari exposes a stable tab identifier.
            return !withinWindow || CFEqual(first.element,second.element)
        }
    }
    private struct NativeWindow {
        let snapshot:DesktopWindowSnapshot
        let element:AXUIElement
        let uuid:UUID
    }
    private static func freshWindows(owner:NSRunningApplication,controller:DesktopWindowController,incarnation:Date)->[NativeWindow]? {
        guard controller.trusted,owner.bundleIdentifier==safari,controller.allows(safari),!owner.isTerminated,
              controller.incarnation(owner)==incarnation,owner.activationPolicy == .regular,
              let rows=rawRows(owner.processIdentifier),let visibleRows=rawRows(owner.processIdentifier,onscreen:true) else{return unavailable("Safari 进程或窗口权限未确认")}
        let app=AXUIElementCreateApplication(owner.processIdentifier);AXUIElementSetMessagingTimeout(app,0.25)
        guard let elements=value(app,kAXWindowsAttribute) as? [AXUIElement],elements.count>0,elements.count<=20 else{return unavailable("Safari 未暴露完整 AX 窗口列表")}
        var mapped:[NativeWindow]=[]
        for e in elements {
            AXUIElementSetMessagingTimeout(e,0.25)
            guard belongs(e,owner.processIdentifier),role(e)==kAXWindowRole,
                  text(e,kAXSubroleAttribute)==kAXStandardWindowSubrole,bool(e,"AXFullScreen") != true,
                  bool(e,kAXMinimizedAttribute)==false,bool(e,kAXModalAttribute) != true,
                  let frame=rect(e),let title=text(e,kAXTitleAttribute) else{return unavailable("Safari 原窗口不是可核验的普通窗口")}
            guard let identity=nativeIdentifier(e),identity.base=="SafariWindow",
                  let uuid=identity.fields["UUID"].flatMap(UUID.init(uuidString:)),
                  identity.fields["IsSecure"]=="false" else{return unavailable("Safari 普通非无痕窗口身份未确认")}
            if let sheets=value(e,"AXSheets") as? [AXUIElement],!sheets.isEmpty{return unavailable("Safari 含当前未处理的系统对话框")}
            let explicit=(value(e,"AXWindowNumber") as? NSNumber)?.uint32Value
            let matches=rows.filter{row in
                guard let id=(row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                      let raw=row[kCGWindowBounds as String] as? [String:Any],let cg=CGRect(dictionaryRepresentation:raw as CFDictionary),
                      sameRect(cg,frame,t:4) else{return false}
                if let explicit=explicit{return id==explicit}
                if let cgTitle=row[kCGWindowName as String] as? String,!cgTitle.isEmpty{return cgTitle==title}
                return true
            }
            guard matches.count==1,let id=(matches[0][kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  !mapped.contains(where:{$0.snapshot.id==id||$0.uuid==uuid||CFEqual($0.element,e)}) else{return unavailable("Safari 原窗口 AX/CG/UUID 身份不能唯一匹配")}
            let snapshot=DesktopWindowSnapshot(id:id,pid:owner.processIdentifier,launchDate:incarnation,app:safari,
                appName:owner.localizedName ?? "Safari",title:title,appURL:owner.bundleURL?.absoluteString,
                documentURL:nil,frame:frame,minimized:false)
            mapped.append(NativeWindow(snapshot:snapshot,element:e,uuid:uuid))
        }
        let knownIDs=Set(mapped.compactMap{$0.snapshot.id})
        // Merge All is app-wide. Another Space may have a browser window
        // that is absent from AXWindows, including during a Space transition.
        for row in rows {
            guard let id=(row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let raw=row[kCGWindowBounds as String] as? [String:Any],
                  let frame=CGRect(dictionaryRepresentation:raw as CFDictionary) else{return unavailable("无法核验 Safari 的其他桌面窗口")}
            if !knownIDs.contains(id),frame.width >= 80,frame.height >= 50 {
                return unavailable("Safari 在其他桌面仍有未核验的窗口，请切到对应桌面点选")
            }
        }
        guard visibleRows.allSatisfy({row in
            if let id=(row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,knownIDs.contains(id){return true}
            return knownBacking(row)
        }) else{return unavailable("另有不可核验的 Safari 可见窗口或对话框")}
        return mapped
    }
    private static func gather(owner:NSRunningApplication,controller:DesktopWindowController,incarnation:Date)->[BrowserWindow]? {
        guard let nativeWindows=freshWindows(owner:owner,controller:controller,incarnation:incarnation) else{return nil}
        let defaultProfile=defaultProfileMenu(owner)
        guard defaultProfile else{return unavailable("Safari 文件菜单无法确认单一默认配置")}
        var mapped:[BrowserWindow]=[]
        for native in nativeWindows {
            guard let c=chrome(native.element),!c.prohibited,c.tabGroups.count==1,
                  let ns=namespace(c,ordinary:true,defaultProfile:defaultProfile),
                  let bar=c.tabGroups.first else{return unavailable("Safari 默认标签组、配置或标签栏未确认")}
            guard let current=tabs(bar) else{return unavailable("Safari 原生标签条的普通/固定数量或控制身份未确认")}
            mapped.append(BrowserWindow(snapshot:native.snapshot,element:native.element,tabs:current.ordinary,pins:current.pinned,namespace:ns,nativeUUID:native.uuid))
        }
        return mapped
    }
    private static func makePlan(_ selected:[DesktopWindowSnapshot],owner:NSRunningApplication,controller:DesktopWindowController)->Plan? {
        failureReason="未核验"
        guard selected.count>=2,selected.count<=12,let launch=controller.incarnation(owner),
              selected.allSatisfy({$0.app==safari && $0.pid==owner.processIdentifier && $0.launchDate==launch && $0.id != nil}),
              Set(selected.compactMap(\.id)).count==selected.count,
              selected.allSatisfy({ saved in controller.current(saved).map{sameIdentity(saved,$0)} == true }) else{return unavailable("所选 Safari 精确窗口身份已变化或数量不足")}
        guard let all=gather(owner:owner,controller:controller,incarnation:launch) else{return nil}
        let ordered=selected.compactMap{ w in all.first{sameIdentity(w,$0.snapshot)} }
        guard ordered.count==selected.count,let first=ordered.first,let ns=first.namespace,
              ordered.allSatisfy({$0.namespace==ns && !$0.tabs.isEmpty && samePins(first.pins,$0.pins,withinWindow:false)}),
              Set(all.map(\.nativeUUID)).count==all.count,
              ordered.flatMap(\.inventory).count<=100,
              all.flatMap(\.inventory).count<=150 else{return unavailable("所选默认标签组或固定标签基线不一致")}
        return Plan(all:all,selected:ordered,incarnation:launch,owner:owner)
    }
    private static func blocked(_ detail:String)->DesktopMergePreview {DesktopMergePreview(status:.blocked,detail:detail,scope:[])}
    static func preview(_ selected:[DesktopWindowSnapshot],owner:NSRunningApplication,controller:DesktopWindowController)->DesktopMergePreview {
        guard let plan=makePlan(selected,owner:owner,controller:controller) else {
            return blocked(failureReason+"；未合并。")
        }
        guard fullMenuCompatible(plan) else {
            return blocked("Safari 全部普通兼容窗口、原生标签内容或合并菜单无法安全核验；未合并。")
        }
        if !allMenuSafe(plan) {
            // Explicit UI scope confirmation is separate from execute. Keep the
            // first selected window first and revalidate every added exact host
            // snapshot before exposing the list; no unselected action is taken here.
            let chosen=Set(selected.compactMap(\.id))
            let other=plan.all.filter{!chosen.contains($0.id)}.sorted{$0.id<$1.id}
            var full=selected
            for w in other {
                guard let current=controller.snapshot(for:w.snapshot.target),sameIdentity(current,w.snapshot),
                      sameRect(current.frame,w.snapshot.frame,t:5),current.title==w.snapshot.title else {
                    return blocked("Safari 其余兼容窗口的精确身份无法核验；未合并。")
                }
                full.append(current)
            }
            return DesktopMergePreview(status:.expand,
                detail:"Safari 原生只能安全确认全部 \(plan.all.count) 个兼容窗口；仅在您确认完整范围后执行。",
                scope:full)
        }
        // Preserve the originally verified host snapshots for its exact scope comparison.
        return DesktopMergePreview(status:.ready,
            detail:"已明确选中 Safari 全部 \(plan.all.count) 个兼容窗口；使用 Safari 原生合并全部窗口。",
            scope:selected)
    }

    private static func menuItem(_ owner:NSRunningApplication)->AXUIElement? {
        let app=AXUIElementCreateApplication(owner.processIdentifier)
        guard let raw=value(app,kAXMenuBarAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else{return nil}
        let bar=unsafeBitCast(raw,to:AXUIElement.self)
        let sections=(children(bar) ?? []).filter{["Window","窗口","視窗"].contains(text($0,kAXTitleAttribute) ?? "")}
        guard sections.count==1 else{return nil}
        let names:Set<String>=["Merge All Windows","合并所有窗口","合併所有視窗","合并全部窗口"]
        let found=(children(sections[0]) ?? []).flatMap{children($0) ?? []}.filter{
            role($0)==kAXMenuItemRole && names.contains(text($0,kAXTitleAttribute) ?? "") && bool($0,kAXEnabledAttribute)==true &&
            belongs($0,owner.processIdentifier) && actions($0).contains(kAXPressAction)
        }
        return found.count==1 ? found[0]:nil
    }
    private static func fullMenuCompatible(_ plan:Plan)->Bool {
        let ordinary=plan.all.flatMap(\.inventory)
        return plan.all.count>=2 && plan.all.count<=12 && ordinary.count<=100 &&
            plan.all.allSatisfy { w in
                w.namespace != nil && w.namespace==plan.destination.namespace && !w.tabs.isEmpty &&
                samePins(plan.destination.pins,w.pins,withinWindow:false)
            } &&
            Set(ordinary).count==ordinary.count && menuItem(plan.owner) != nil
    }
    private static func allMenuSafe(_ plan:Plan)->Bool {
        plan.all.count==plan.selected.count && fullMenuCompatible(plan)
    }
    private static func wait(_ ms:UInt64=100)async {try? await Task.sleep(nanoseconds:ms*1_000_000)}
    private static func axElement(_ v:CFTypeRef?)->AXUIElement? {
        guard let raw=v,CFGetTypeID(raw)==AXUIElementGetTypeID() else{return nil}
        return unsafeBitCast(raw,to:AXUIElement.self)
    }
    private static func pointerIdle(owner:NSRunningApplication) async ->Bool {
        for _ in 0..<12 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier==owner.processIdentifier,
               !CGEventSource.buttonState(.hidSystemState,button:.left),
               !CGEventSource.buttonState(.combinedSessionState,button:.left){return true}
            await wait(85)
        }
        return false
    }
    private static func unchanged(_ before:BrowserWindow,_ after:BrowserWindow)->Bool {
        sameIdentity(before.snapshot,after.snapshot) && before.nativeUUID==after.nativeUUID && before.inventory==after.inventory &&
            samePins(before.pins,after.pins,withinWindow:true) && sameRect(before.snapshot.frame,after.snapshot.frame,t:6)
    }
    private static func nativeAll(_ plan:Plan,controller:DesktopWindowController) async -> DesktopWindowResponse {
        guard allMenuSafe(plan),let first=plan.selected.first,
              let current=freshWindows(owner:plan.owner,controller:controller,incarnation:plan.incarnation)?.first(where:{$0.uuid==first.nativeUUID}),
              actions(current.element).contains(kAXRaiseAction) else{return DesktopWindowResponse(false,"Safari 原生全窗口合并范围或首选窗口未能核验；未操作。")}
        _=plan.owner.activate()
        let raised=AXUIElementPerformAction(current.element,kAXRaiseAction as CFString)
        guard raised == .success || raised == .cannotComplete else{return DesktopWindowResponse(false,"Safari 未确认指定承载窗口前置；未合并。")}
        var focused=false
        for _ in 0..<12 {
            let app=AXUIElementCreateApplication(plan.owner.processIdentifier)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier==plan.owner.processIdentifier,
               let window=axElement(value(app,kAXFocusedWindowAttribute)),
               nativeIdentifier(window)?.fields["UUID"].flatMap(UUID.init(uuidString:))==first.nativeUUID {focused=true;break}
            await wait(90)
        }
        guard focused,await pointerIdle(owner:plan.owner),
              let checked=gather(owner:plan.owner,controller:controller,incarnation:plan.incarnation),
              checked.count==plan.all.count,
              plan.all.allSatisfy({before in checked.first(where:{$0.id==before.id}).map{unchanged(before,$0)}==true}),
              let menu=menuItem(plan.owner) else{return DesktopWindowResponse(false,"Safari 首选窗口焦点或已确认的全部范围变化；未合并。")}
        let wanted=plan.all.flatMap(\.inventory).sorted(),ids=Set(plan.all.map(\.id))
        let request=AXUIElementPerformAction(menu,kAXPressAction as CFString)
        guard request == .success || request == .cannotComplete else{return DesktopWindowResponse(false,"Safari 拒绝原生合并命令。")}
        for _ in 0..<28 {
            await wait()
            if let after=gather(owner:plan.owner,controller:controller,incarnation:plan.incarnation),
               after.count==1,let remaining=after.first,ids.contains(remaining.id),remaining.namespace==plan.destination.namespace,
               samePins(plan.destination.pins,remaining.pins,withinWindow:false),remaining.inventory.sorted()==wanted {
                let anchor=plan.destination.snapshot
                let preserved=remaining.nativeUUID==plan.destination.nativeUUID && sameRect(remaining.snapshot.frame,anchor.frame,t:6)
                return DesktopWindowResponse(preserved,
                    preserved ? "已核验选中的全部 Safari 窗口原生合并；标签全部保留，首选窗口及原位置保留。" : "已核验原生标签合并，但 Safari 改变承载窗口或位置；未额外移动窗口。",
                    window:remaining.snapshot)
            }
        }
        return DesktopWindowResponse(false,"已请求 Safari 原生合并，但未能核验全部窗口和标签；未继续操作。")
    }
    static func merge(_ selected:[DesktopWindowSnapshot],owner:NSRunningApplication,controller:DesktopWindowController) async ->DesktopWindowResponse {
        guard let plan=makePlan(selected,owner:owner,controller:controller) else {
            return DesktopWindowResponse(false,failureReason+"；未操作。")
        }
        guard allMenuSafe(plan) else {
            return DesktopWindowResponse(false,"Safari 只执行已明确选中且可核验的全部兼容窗口；未合并其他窗口。")
        }
        _=owner.activate();await wait(180)
        guard let current=makePlan(selected,owner:owner,controller:controller),
              allMenuSafe(current),current.all.map(\.id).sorted()==plan.all.map(\.id).sorted(),
              current.all.allSatisfy({w in plan.all.first(where:{$0.id==w.id}).map{unchanged($0,w)}==true}) else {
            return DesktopWindowResponse(false,"Safari 的实际窗口或标签范围在确认后变化；未操作。")
        }
        return await nativeAll(current,controller:controller)
    }
}
