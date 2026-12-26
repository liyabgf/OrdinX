import AppKit
import ApplicationServices

// One instance per turn. AX calls are synchronous cross-process IPC; keep them
// off the main actor, including during cancellation and slow app responses.
actor ComputerUI {
    enum Op:String { case inspect, read, set_value, activate, assert_state, wait_until }
    private struct Node {
        let element:AXUIElement
        let parent:String?
        let index:Int
        let info:Info
    }
    private struct Info:Equatable {
        let role:String, subrole:String?, identifier:String?, label:String?
        let enabled:Bool?, readable:Bool, writable:Bool, press:Bool
    }
    #if PROBE
    @MainActor static var fixturePID:pid_t?
    private let expectedPID:pid_t?
    @MainActor init(expectedPID:pid_t?=nil) {self.expectedPID=expectedPID ?? Self.fixturePID}
    #endif
    private var typing:AXUIElement?
    private func inputFocus()throws->AXUIElement {
        deadline=ContinuousClock.now.advanced(by:.seconds(1))
        guard AXIsProcessTrusted() else{throw denied}
        guard let active=NSWorkspace.shared.frontmostApplication else{throw stale}
        #if PROBE
        guard active.processIdentifier==expectedPID else{throw stale}
        #endif
        let application=AXUIElementCreateApplication(active.processIdentifier)
        try require(AXUIElementSetMessagingTimeout(application,0.25))
        guard let value=try attribute(application,kAXFocusedUIElementAttribute),CFGetTypeID(value)==AXUIElementGetTypeID() else{throw stale}
        let field=value as! AXUIElement
        try require(AXUIElementSetMessagingTimeout(field,0.25))
        var pid:pid_t=0
        try require(AXUIElementGetPid(field,&pid))
        guard pid==active.processIdentifier,active.isActive,try string(field,kAXSubroleAttribute) != kAXSecureTextFieldSubrole else{throw unsupported}
        return field
    }
    func beginTyping()throws {typing=try inputFocus()}
    func checkTyping()throws {
        guard let typing,CFEqual(typing,try inputFocus()) else{throw Problem("输入焦点变化，已停止，可能已输入部分内容。")}
    }
    private var app:NSRunningApplication?
    private var root:AXUIElement?
    private var window:AXUIElement?
    private var nodes=[String:Node]()
    // Re-expanding a page must not mint additional usable aliases for an action.
    private var slots=[String:[Int:String]]()
    private var snapshots=[String:(token:String,value:String)]()
    private var deadline=ContinuousClock.now
    private let stale=Problem("应用、窗口或控件已变化，请重新 inspect；不要重放动作。")
    private let denied=Problem("请核对辅助功能权限。")
    private let unsupported=Problem("控件不支持此操作。")

    private func guardIPC()throws {
        try Task.checkCancellation()
        guard ContinuousClock.now<deadline else{throw Problem("界面查询超时。")}
    }
    private func require(_ code:AXError)throws {
        switch code {
        case .success:return
        case .apiDisabled:throw denied
        case .invalidUIElement:throw stale
        case .attributeUnsupported,.actionUnsupported:throw unsupported
        default:throw Problem("应用未响应或接口不可用（\(code.rawValue)）。")
        }
    }
    private func bind(_ e:AXUIElement)throws {
        try guardIPC()
        var pid:pid_t=0
        try require(AXUIElementGetPid(e,&pid))
        guard pid==app?.processIdentifier else{throw stale}
        try require(AXUIElementSetMessagingTimeout(e,0.25))
    }
    private func attribute(_ e:AXUIElement,_ key:String)throws->CFTypeRef? {
        try guardIPC()
        var result:CFTypeRef?
        let code=AXUIElementCopyAttributeValue(e,key as CFString,&result)
        if code == .noValue || code == .attributeUnsupported {return nil}
        try require(code)
        return result
    }
    private func string(_ e:AXUIElement,_ key:String)throws->String? {
        guard let value=try attribute(e,key) else{return nil}
        guard let s=value as? String,s.utf8.count<=4096 else{throw unsupported}
        return s
    }
    private func focused(_ e:AXUIElement)throws->AXUIElement {
        guard let value=try attribute(e,kAXFocusedWindowAttribute),CFGetTypeID(value)==AXUIElementGetTypeID() else{throw stale}
        return value as! AXUIElement
    }
    private func current()throws {
        try guardIPC()
        guard AXIsProcessTrusted() else{throw denied}
        guard let app,!app.isTerminated,app.isActive,let root,let window,
              CFEqual(try focused(root),window) else{throw stale}
    }
    // Never get AXValue to build the catalogue. A button title may itself
    // contain private text; don't fetch window titles or field descriptions.
    private func inspect(_ e:AXUIElement)throws->Info {
        try bind(e)
        guard let role=try string(e,kAXRoleAttribute),role.utf8.count<=100 else{throw unsupported}
        let sub=try string(e,kAXSubroleAttribute)
        guard sub != kAXSecureTextFieldSubrole,role != kAXSecureTextFieldSubrole else{throw unsupported}
        let identifier=try string(e,kAXIdentifierAttribute)
        let enabled=try attribute(e,kAXEnabledAttribute) as? Bool
        var attrs:CFArray?,actions:CFArray?
        try guardIPC()
        try require(AXUIElementCopyAttributeNames(e,&attrs))
        let read=(attrs as? [String])?.contains(kAXValueAttribute)==true
        var writable=DarwinBoolean(false)
        if read && enabled==true && [kAXTextFieldRole,kAXTextAreaRole,kAXComboBoxRole].contains(role) {
            try guardIPC()
            if AXUIElementIsAttributeSettable(e,kAXValueAttribute as CFString,&writable) != .success {writable=false}
        }
        try guardIPC()
        let press=enabled==true && AXUIElementCopyActionNames(e,&actions) == .success && (actions as? [String])?.contains(kAXPressAction)==true
        let label=press || [kAXButtonRole,kAXCheckBoxRole,kAXRadioButtonRole].contains(role) ? try string(e,kAXTitleAttribute):nil
        return Info(role:role,subrole:sub,identifier:identifier,label:label,enabled:enabled,readable:read,writable:writable.boolValue,press:press)
    }
    private func children(_ e:AXUIElement,_ index:Int,_ count:Int)throws->[AXUIElement] {
        try guardIPC()
        var values:CFArray?
        try require(AXUIElementCopyAttributeValues(e,kAXChildrenAttribute as CFString,index,count,&values))
        guard let list=values as? [AXUIElement],list.count==count else{throw stale}
        return list
    }
    // Retain exact references. Indices only detect changes, never retarget.
    private func resolve(_ id:String)throws->Node {
        guard let node=nodes[id] else{throw stale}
        try current()
        var cursor=node
        while let key=cursor.parent {
            guard let parent=nodes[key],let child=try children(parent.element,cursor.index,1).first,
                  CFEqual(child,cursor.element) else{throw stale}
            cursor=parent
        }
        guard let window,CFEqual(window,cursor.element),try inspect(node.element)==node.info else{throw stale}
        return node
    }
    private func value(_ node:Node)throws->String {
        guard node.info.readable,let raw=try attribute(node.element,kAXValueAttribute) else{throw unsupported}
        let text=(raw as? String) ?? (raw as? NSNumber)?.stringValue
        guard let text,text.utf8.count<=16_000 else{throw Problem("只支持不超过 16000 字节的文本或数值，不返回截断快照。")}
        return text
    }
    private func describe(_ id:String,_ info:Info)->Object {
        var row:Object=["target":id,"role":info.role,"readable":info.readable,"set_value":info.writable,"activate":info.press]
        row["enabled"]=info.enabled
        row["label"]=info.label.map{String($0.prefix(100))}
        return row
    }
    private func page(_ target:String?,_ offset:Int)throws->Object {
        var result:Object=["operation":"inspect"]
        let parent:String,element:AXUIElement
        if let target {
            parent=target; element=try resolve(target).element
        }else{
            nodes.removeAll();slots.removeAll();snapshots.removeAll();root=nil;window=nil
            guard offset==0,let front=NSWorkspace.shared.frontmostApplication,front.processIdentifier != getpid() else{throw stale}
            #if PROBE
            guard front.processIdentifier==expectedPID else{throw stale}
            #endif
            app=front
            let application=AXUIElementCreateApplication(front.processIdentifier)
            try bind(application);root=application
            element=try focused(application);window=element
            let info=try inspect(element)
            guard info.role==kAXWindowRole else{throw stale}
            parent=UUID().uuidString
            nodes[parent]=Node(element:element,parent:nil,index:0,info:info)
        }
        result["app"]=app?.bundleIdentifier ?? app?.localizedName
        result["target"]=parent
        var total=0
        try guardIPC()
        let code=AXUIElementGetAttributeValueCount(element,kAXChildrenAttribute as CFString,&total)
        if code != .attributeUnsupported && code != .noValue {try require(code)}
        guard offset>=0,offset<=total else{throw Problem("offset 超出范围。")}
        let count=min(16,total-offset)
        guard slots.values.reduce(0,{$0+$1.count})+count<=1024 else{throw Problem("本次目录已满，请重新 inspect。")}
        var rows=[Object]()
        if count>0 {
            for (i,e) in try children(element,offset,count).enumerated() {
                do {
                    let info=try inspect(e),index=offset+i
                    if let id=slots[parent]?[index],let old=nodes[id],CFEqual(old.element,e),old.info==info {
                        rows.append(describe(id,info))
                    }else{
                        if let id=slots[parent]?[index] {nodes[id]=nil;snapshots[id]=nil}
                        let id=UUID().uuidString
                        slots[parent,default:[:]][index]=id
                        nodes[id]=Node(element:e,parent:parent,index:index,info:info)
                        rows.append(describe(id,info))
                    }
                }catch is CancellationError{throw CancellationError()}
                catch{rows.append(["unavailable":true])}
            }
        }
        try current()
        result["children"]=rows
        if offset+count<total {result["next"]=offset+count}
        return result
    }

    private var busy=false
    func perform(_ op:Op,_ args:Object,check:@MainActor ()throws->Void)async throws->Object {
        guard !busy else{throw Problem("上一次界面操作尚未结束。")}
        busy=true
        defer{busy=false}
        try await check()
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else{throw denied}
        deadline=ContinuousClock.now.advanced(by:.seconds(4))
        let target=args["target"] as? String
        if op == .inspect {
            guard args["target"]==nil || target != nil else{throw stale}
            return try page(target,try integer(args,"offset",default:0))
        }
        guard let id=target else{throw stale}
        var receipt:Object=["operation":op.rawValue,"target":id]
        if op == .read {
            snapshots[id]=nil
            let node=try resolve(id),text=try value(node)
            try current()
            receipt["value"]=text
            if node.info.writable {
                let token=UUID().uuidString
                snapshots[id]=(token,text);receipt["snapshot"]=token
            }
            return receipt
        }
        guard let text=op == .activate ? "":args["text"] as? String,text.utf8.count<=16000 else{throw Problem("请指定 text（最多 16000 字节）。")}
        if op == .wait_until || op == .assert_state {
            let ms=op == .wait_until ? try integer(args,"timeout_ms",default:2000):0
            guard (0...30000).contains(ms) else{throw Problem("timeout_ms 超出范围。")}
            let end=ContinuousClock.now.advanced(by:.milliseconds(ms))
            var samples=0
            while true {
                deadline=ContinuousClock.now.advanced(by:.seconds(2))
                samples+=1
                let matches=try value(resolve(id)).utf8.elementsEqual(text.utf8)
                try current()
                if matches || ContinuousClock.now>=end {
                    receipt["matched"]=matches;receipt["samples"]=samples
                    return receipt
                }
                try await ContinuousClock().sleep(until:min(end,ContinuousClock.now.advanced(by:.milliseconds(100))))
                try await check()
            }
        }
        // Actor hop may wait behind owner input. Re-resolve only afterwards,
        // with no suspension between the final value check and the AX call.
        try await check()
        let node=try resolve(id)
        try current()
        if op == .set_value {
            guard node.info.writable,let old=snapshots.removeValue(forKey:id),old.token==args["snapshot"] as? String,
                  try value(node).utf8.elementsEqual(old.value.utf8) else{throw Problem("缺少有效快照或内容已变，未写入；请重新 read 并核对。")}
        }else{guard node.info.press else{throw unsupported}}
        try guardIPC()
        guard app?.isActive==true,AXIsProcessTrusted() else{throw stale}
        // Never automatically repeat an AX dispatch, even on timeout.
        let code:AXError
        if op == .set_value {
            code=AXUIElementSetAttributeValue(node.element,kAXValueAttribute as CFString,text as CFString)
        }else{
            nodes[id]=nil;snapshots[id]=nil
            code=AXUIElementPerformAction(node.element,kAXPressAction as CFString)
        }
        receipt["dispatch"]=code == .success ? "accepted":"attempted"
        if code != .success {receipt["ax_error"]=code.rawValue;return receipt}
        if op == .set_value {
            do {
                try await check()
                receipt["matched"]=try value(resolve(id)).utf8.elementsEqual(text.utf8)
            }catch is CancellationError{throw CancellationError()}
            catch{receipt["verification"]="unknown"}
        }
        return receipt
    }
    private func integer(_ args:Object,_ key:String,default fallback:Int)throws->Int {
        guard let raw=args[key] else{return fallback}
        guard let n=raw as? Int,CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID() else{throw Problem("需要整数。")}
        return n
    }
}
