import AppKit
import ApplicationServices

@MainActor final class TestForm:NSObject {
    let field=NSTextField(string:"seed")
    let status=NSTextField(labelWithString:"pending")
    let window=NSWindow(contentRect:NSRect(x:100,y:120,width:340,height:245),styleMask:[.titled],backing:.buffered,defer:false)
    let second=NSWindow(contentRect:NSRect(x:120,y:140,width:220,height:140),styleMask:[.titled],backing:.buffered,defer:false)
    var saves=0
    func start(){
        let secret=NSSecureTextField(string:"never-return")
        let save=NSButton(title:"Save",target:self,action:#selector(commit))
        let edit=NSButton(title:"Edit",target:self,action:#selector(change))
        let other=NSButton(title:"Switch",target:self,action:#selector(switchWindow))
        for (i,view) in ([field,secret,save,edit,other,status] as [NSControl]).enumerated(){
            view.frame=NSRect(x:15,y:205-38*i,width:300,height:32)
            window.contentView!.addSubview(view)
        }
        let group=NSBox(frame:NSRect(x:320,y:10,width:15,height:12))
        group.title="More"
        for i in 0..<18 {
            let item=NSButton(title:"Item \(i)",target:nil,action:nil)
            item.frame=NSRect(x:0,y:0,width:10,height:10)
            group.contentView?.addSubview(item)
        }
        window.contentView!.addSubview(group)
        window.title="OrdinX · Synthetic AX test"
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        NSApp.activate(ignoringOtherApps:true)
    }
    @objc func change(){field.stringValue="intervening"}
    @objc func switchWindow(){second.makeKeyAndOrderFront(nil)}
    @objc func commit(){
        saves+=1
        let value="\(saves):"+field.stringValue
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35){self.status.stringValue=value}
    }
}

#if !HOST_AX
@main
#endif
@MainActor struct ComputerUIProbe {
    static func main()async throws {
        let app=NSApplication.shared
        if CommandLine.arguments.contains("--child") {
            app.setActivationPolicy(.regular)
            let form=TestForm()
            DispatchQueue.main.async{form.start()}
            DispatchQueue.main.asyncAfter(deadline:.now()+20){exit(2)}
            withExtendedLifetime(form){app.run()};return
        }
        app.setActivationPolicy(.prohibited)
        guard AXIsProcessTrusted() else{
            do{_=try await ComputerUI(expectedPID:-1).perform(.inspect,[:],check:{});fatalError()}
            catch{precondition(error.localizedDescription.contains("辅助功能"))}
            print("AX denial PASS; positive path SKIP")
            if CommandLine.arguments.contains("--live"){exit(77)}
            return
        }
        guard CommandLine.arguments.contains("--live") else{print("SKIP: pass --live to test own child");exit(77)}
        try await withFixture {child in try await verify(child)}
    }
    static func withFixture(_ test:(Process)async throws->Void)async throws {
        let child=Process()
        child.executableURL=Bundle.main.executableURL!;child.arguments=["--child"]
        try child.run()
        defer{if child.isRunning{child.terminate()};child.waitUntilExit()}
        ComputerUI.fixturePID=child.processIdentifier
        defer{ComputerUI.fixturePID=nil}
        for _ in 0..<50 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier==child.processIdentifier {break}
            try await Task.sleep(for:.milliseconds(100))
        }
        try await Task.sleep(for:.milliseconds(200))
        try await test(child)
    }
    static func verify(_ child:Process)async throws {
        let ui=ComputerUI()
        var allowed=true
        func check()throws{guard child.isRunning,allowed else{throw Problem("revoked")}}
        func run(_ op:ComputerUI.Op,_ args:Object=[:])async throws->Object{
            let result=try await ui.perform(op,args,check:check)
            let data=String(decoding:try JSONSerialization.data(withJSONObject:result),as:UTF8.self)
            precondition(!data.contains("never-return"))
            if op != .read {precondition(!["seed","测试","intervening","pending"].contains(where:data.contains))}
            return result
        }
        func reject(_ op:ComputerUI.Op,_ args:Object)async throws {
            do{_=try await run(op,args);throw TestError.unexpectedSuccess}
            catch is Problem{}
        }
        try await ui.beginTyping();try await ui.checkTyping()
        let initial=try await run(.inspect)
        let page=try await run(.inspect)
        try await reject(.inspect,["target":initial["target"]!])
        let rows=page["children"] as! [Object]
        precondition(rows.contains{$0["unavailable"] as? Bool==true})
        func target(_ key:String,_ name:String)throws->String {
            let matches=rows.filter{$0[key] as? String==name}
            guard matches.count==1,let id=matches.first?["target"] as? String else{throw Problem("missing or duplicate "+name)}
            return id
        }
        let region=try target("role",kAXGroupRole)
        let first=try await run(.inspect,["target":region])
        guard let next=first["next"] as? Int,next==16 else{throw Problem("pagination")}
        let last=try await run(.inspect,["target":region,"offset":next])
        precondition(last["next"]==nil && (last["children"] as! [Object]).count>=2)
        print("AX nested page PASS")
        var hits=[String]()
        for row in rows where row["role"] as? String==kAXStaticTextRole {
            let test=try await run(.assert_state,["target":row["target"]!,"text":"pending"])
            if test["matched"] as? Bool==true {hits.append(row["target"] as! String)}
        }
        guard hits.count==1 else{throw Problem("ambiguous status")}
        let field=try target("role",kAXTextFieldRole),status=hits[0],save=try target("label","Save")
        let switcher=try target("label","Switch"),edit=try target("label","Edit")
        let sub=try await run(.inspect,["target":page["target"]!,"offset":1])
        precondition((sub["children"] as! [Object]).count==rows.count-1)
        let duplicate=(sub["children"] as! [Object]).first{$0["label"] as? String=="Save"}
        precondition(duplicate?["target"] as? String==save)
        try await reject(.set_value,["target":field,"text":"blind"])
        let old=try await run(.read,["target":field]);precondition(old["value"] as? String=="seed")
        _=try await run(.activate,["target":edit])
        let changed=try await run(.wait_until,["target":field,"text":"intervening"]);precondition(changed["matched"] as? Bool==true)
        try await reject(.set_value,["target":field,"text":"blind","snapshot":old["snapshot"]!])
        let fresh=try await run(.read,["target":field])
        let write:Object=["target":field,"text":"测试","snapshot":fresh["snapshot"]!]
        var checks=0
        do{_=try await ui.perform(.set_value,write,check:{checks+=1;if checks==2 {throw Problem("revoked")}});fatalError()}
        catch{precondition(checks==2 && error.localizedDescription=="revoked")}
        let reread=try await run(.read,["target":field]);precondition(reread["value"] as? String=="intervening")
        let set=try await run(.set_value,["target":field,"text":"测试","snapshot":reread["snapshot"]!])
        precondition(set["matched"] as? Bool==true && set["dispatch"] as? String=="accepted")
        try await reject(.set_value,["target":field,"text":"测试","snapshot":reread["snapshot"]!])
        let timeout=try await run(.wait_until,["target":status,"text":"1:测试","timeout_ms":0]);precondition(timeout["matched"] as? Bool==false && timeout["samples"] as? Int==1)
        let press=try await run(.activate,["target":save]);precondition(press["dispatch"] as? String=="accepted")
        try await reject(.activate,["target":save])
        for op in [ComputerUI.Op.wait_until,.assert_state] {
            let outcome=try await run(op,["target":status,"text":"1:测试"]);precondition(outcome["matched"] as? Bool==true)
        }
        print("AX discovery / secure exclusion / stale edit / revoked dispatch / readback / save / wait PASS")
        let waiter=Task{try await run(.wait_until,["target":status,"text":"unreachable","timeout_ms":30000])}
        try await Task.sleep(for:.milliseconds(160));waiter.cancel()
        do{_=try await waiter.value;fatalError()}catch is CancellationError{}
        allowed=false;try await reject(.activate,["target":switcher]);allowed=true
        _=try await run(.activate,["target":switcher]);try await Task.sleep(for:.milliseconds(150))
        try await reject(.read,["target":field])
        do{try await ui.checkTyping();throw TestError.unexpectedSuccess}catch is Problem{}
        print("AX cancellation / denial / changed window and typing focus PASS")
    }
    enum TestError:Error {case unexpectedSuccess}
}
