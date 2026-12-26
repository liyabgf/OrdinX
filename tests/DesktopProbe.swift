import SwiftUI
@main struct Probe{
    @MainActor static func main()async throws{
        let args=CommandLine.arguments
        let root=URL(fileURLWithPath:args[1])
        if args.last=="together" || args.last=="again"{
            try await verifyWork(root,port:args[2],reopen:args.last=="again")
            return
        }
        if args.last=="make" || args.last=="reuse" {
            try await verifyShelf(root,port:args[2],phase:args.last!,screen:args[3])
            return
        }
        precondition(Pane.restored("作品") == .split && Pane.restored("对话") == .talk)
        let d=Desk()
        if args.last=="reopen" {
            d.boot()
            precondition(d.provider.key.isEmpty && d.provider.model=="fixture")
            precondition(d.filename=="摘录.md" && d.pane == .split && d.hasSelection)
            precondition(d.goal=="明天再发" && d.citation?.text=="甲乙")
            precondition(!d.recent.contains(where:{$0.title.contains("TEMP-ONLY")}))
            try await d.blank(false)
            d.goal="还没发过的第一句"
            try await d.blank(true)
            d.goal="TEMP-ONLY"
            try await d.blank(false)
            precondition(d.goal=="还没发过的第一句")
            try d.remember()
            let fresh=Desk()
            fresh.boot()
            precondition(fresh.goal=="还没发过的第一句" && fresh.root==nil && fresh.provider.key.isEmpty)
            print("cross-process restore passed")
            return
        }
        try d.load(root)
        precondition(d.text=="before")
        d.provider=Provider(address:"http://127.0.0.1:"+args[2]+"/v1/",model:"fixture",key:"synthetic-test-value")
        let initialModel=d.provider
        d.pane = .talk
        d.goal="更新计划"
        d.send()
        d.goal="保留日期"
        d.send()
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        print(d.error ?? "returned",d.base,d.text,d.messages.map{$0.body});fflush(stdout)
        guard d.error==nil,d.base==0,d.text=="before",d.candidate?.id==1,d.messages.contains(where:{$0.body=="保留日期"}),d.messages.contains(where:{$0.proposal != nil}),d.peers.isEmpty else{throw Problem("turn failed")}
        precondition(d.pane == .talk)
        d.browse(1);try await d.waitForBrowse()
        precondition(d.text=="model" && d.pendingDraft)
        d.browse(0);try await d.waitForBrowse()
        d.text="human"
        d.saveFile()
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.base==2 && d.text=="human" && d.previous=="before")
        d.goal="继续"
        d.send()
        while d.locked && d.attempts==0 {try await Task.sleep(nanoseconds:20_000_000)}
        try await Task.sleep(nanoseconds:150_000_000)
        d.stop()
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.base==2 && d.selected==3 && d.pendingDraft && d.text=="draft" && d.versions.first?.state=="stopped")
        precondition(d.version?.changes["plan"]=="modified" && d.previous=="human")
        let capture=NSHostingView(rootView:Surface().environmentObject(d))
        capture.frame=NSRect(x:0,y:0,width:1180,height:760)
        capture.layoutSubtreeIfNeeded()
        if let image=capture.bitmapImageRepForCachingDisplay(in:capture.bounds){
            capture.cacheDisplay(in:capture.bounds,to:image)
            try image.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:args[3]+".handoff.png"))
        }
        d.selection=TextSelection(range:d.text.startIndex..<d.text.index(d.text.startIndex,offsetBy:3))
        d.takeSelection();try await d.waitForBrowse()
        precondition(d.text=="human\ndra" && d.dirty && d.compare)
        d.discardEdit()
        d.browse(3);try await d.waitForBrowse()
        precondition(d.text=="draft")
        d.commit(.restore(3,adopt:false))
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.base==4 && d.text=="draft")
        let stale=try? Core.call(["desktop",root.path],["op":"edit","base":2,"text":"stale","name":d.filename])
        precondition(stale==nil)
        let host="http://127.0.0.1:"+args[2]
        for suffix in ["","/","/v1","/v1/","/v1/chat/completions"] {
            let url=try Provider(address:host+suffix).endpoint()
            precondition(url.absoluteString==host+"/v1/chat/completions")
        }
        let bad=Provider(address:host+"/v1/responses")
        precondition((try? bad.endpoint())==nil)
        for (suffix,name,expected) in [("/proxy/v1","absent","模型或部署"),("/custom/chat/completions","fixture","找不到这个接口")]{
            d.provider=Provider(address:host+suffix,model:name,key:"synthetic-test-value")
            d.goal="告诉我你能干什么"
            d.send()
            while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
            let report=d.messages.last?.body ?? ""
            print(report)
            precondition(d.base==4 && report.contains("404") && report.contains(expected))
            precondition(!report.contains("Model(") && !report.contains("synthetic-test-value"))
        }
        d.provider=initialModel
        d.goal="部分写入"
        d.send()
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.base==4 && d.text=="draft" && d.versions.first?.state=="review")
        precondition(d.messages.contains(where:{$0.body.contains("失败") && $0.detail?.contains("rejected")==true}))
        d.browse(7);try await d.waitForBrowse()
        precondition(d.text=="partial" && d.previous=="draft")
        d.browse(4);try await d.waitForBrowse()
        precondition(d.inputVersion==4 && d.currentOnly)
        try await checkStreamFailures(host)
        d.provider.streaming=true
        d.goal="新增报告"
        d.send()
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        print(d.base,d.filename,d.messages.last?.body ?? "");fflush(stdout)
        precondition(d.base==4 && d.candidate?.id==8 && d.messages.contains{$0.body=="已完成"})
        d.browse(8);try await d.waitForBrowse()
        precondition(d.filename=="z.txt" && d.text=="report")
        d.browse(4);try await d.waitForBrowse()
        precondition(d.messages.contains(where:{$0.detail?.contains("checked")==true}))
        d.goal="中断测试"
        d.send()
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.base==4 && d.versions.first?.state=="stopped")
        d.browse(9);try await d.waitForBrowse()
        d.browse(d.selected,name:"plan");try await d.waitForBrowse()
        precondition(d.text=="draft")
        d.browse(4);try await d.waitForBrowse()
        var check=Provider(address:"https://example.invalid/v1",model:"fixture",key:"mock")
        check.setAddress("https://example.invalid/v1/")
        precondition(check.key=="mock")
        check.setAddress("https://other.invalid/v1")
        precondition(check.key.isEmpty && (try? check.validate())==nil)
        d.provider=Provider(address:host,model:"fixture",key:"  synthetic-test-value  ")
        d.goal="timeout-test"
        d.send()
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.messages.contains{$0.body=="recovered"} && d.base==4)
        d.browse(10);try await d.waitForBrowse()
        precondition(d.filename=="count" && d.text=="once\n")
        d.commit(.restore(10,adopt:true))
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.base==11)
        for (name,key,expected) in [("unauthorized","synthetic-test-value","已附密钥"),("anonymous","","未附密钥")]{
            d.provider=Provider(address:host,model:name,key:key)
            d.goal="auth"
            d.send()
            while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
            let report=d.messages.last?.body ?? ""
            print(report)
            precondition(report.contains("401") && report.contains(expected) && !report.contains("synthetic-test-value"))
        }
        d.provider=Provider(address:host,model:"fixture",key:"synthetic-test-value")
        d.goal="停止再接手"
        d.send()
        while d.locked && d.attempts==0{try await Task.sleep(nanoseconds:20_000_000)}
        try await Task.sleep(nanoseconds:250_000_000)
        d.stop()
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.pendingDraft && d.text=="handoff")
        d.goal="接着做"
        d.send()
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        print("Handoff:",d.error ?? "",d.messages.last?.body ?? "");fflush(stdout)
        precondition(d.messages.contains(where:{$0.body=="接续成功"}) && d.text=="handoff" && d.pendingDraft && d.base==11)
        d.selection=TextSelection(range:d.text.startIndex..<d.text.index(d.text.startIndex,offsetBy:4))
        d.takeSelection();try await d.waitForBrowse()
        d.saveFile()
        while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.text=="once\nhand" && d.base==16 && d.previous=="once\n")
        try await d.blank(false)
        precondition(d.root==nil)
        d.goal="直接聊天"
        d.send()
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        guard let ordinary=d.root else{throw Problem("chat was not created")}
        precondition(d.messages.last?.body=="聊天成功")
        d.retain("保留此句")
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.text=="保留此句")
        d.commit(.create("摘录.md","现场甲乙。"))
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        d.selection=TextSelection(range:d.text.range(of:"甲乙")!)
        d.quoteSelection()
        try d.stage(Mark.badge,name:"合成图片.png")
        d.goal="看这一句"
        d.send()
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        precondition(d.messages.last?.body=="已收到原句和图片")
        guard let ref=d.messages.first(where:{$0.citation != nil})?.citation else{throw Problem("lost quote")}
        d.showSource(ref);try await d.waitForBrowse()
        precondition(d.hasSelection && d.selected==ref.version)
        d.browse(d.base);try await d.waitForBrowse()
        d.browse(d.selected,name:"摘录.md");try await d.waitForBrowse()
        d.selection=TextSelection(range:d.text.range(of:"甲乙")!)
        d.quoteSelection()
        d.goal="明天再发"
        try await d.blank(true)
        d.goal="TEMP-ONLY"
        d.send()
        while d.locked {try await Task.sleep(nanoseconds:20_000_000)}
        guard let temp=d.root else{throw Problem("missing temporary conversation")}
        precondition(d.messages.last?.body=="临时回复")
        try await d.visit(ordinary)
        precondition(!FileManager.default.fileExists(atPath:temp.path))
        precondition(d.goal=="明天再发" && d.hasSelection && d.citation?.text=="甲乙")
        try d.remember()
        let view=NSHostingView(rootView:Surface().environmentObject(d))
        view.frame=NSRect(x:0,y:0,width:1180,height:780)
        view.layoutSubtreeIfNeeded()
        if let image=view.bitmapImageRepForCachingDisplay(in:view.bounds){
            view.cacheDisplay(in:view.bounds,to:image)
            try image.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:args[3]))
        }
        print("desktop probe passed")
    }
}

@MainActor func checkStreamFailures(_ host:String)async throws {
    let provider=Provider(address:host,model:"stream-probe",key:"synthetic-test-value",streaming:true)
    for (name,hint) in [("quota","额度"),("unknown","模型服务"),("shape","流式显示回复")] {
        let request:Object=["messages":[["role":"user","content":name]]]
        do {
            _=try await provider.reply(request,automaticRetry:true,onRetry:{_ in preconditionFailure()},onText:{_ in preconditionFailure()})
            preconditionFailure("Unexpectedly accepted an invalid stream")
        } catch let error as Problem {
            let text=error.localizedDescription
            precondition(text.contains(hint) && !text.contains(provider.token))
        }
    }
}
