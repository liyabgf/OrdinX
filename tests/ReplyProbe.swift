import SwiftUI

@main struct ReplyProbe{
    @MainActor static func main()async throws{
        // Independent of the main run loop; the outer runner may lack signal permission.
        let deadline=DispatchWorkItem {
            fputs("Reply: probe deadline exceeded (34s)\n",stderr)
            _exit(124)
        }
        DispatchQueue.global().asyncAfter(deadline:.now()+34,execute:deadline)
        defer{deadline.cancel()}
        print("Reply: HTML snapshot");fflush(stdout)
        let page:Data
        do {page=try await Desk.htmlSnapshot("<!doctype html><h1>合成页面</h1><button>点按</button>",width:600)}
        catch {
            fputs("Reply: HTML snapshot failed: \(error.localizedDescription)\n",stderr)
            exit(1)
        }
        precondition(page.starts(with:[137,80,78,71,13,10,26,10]))
        print("Reply: static inspection");fflush(stdout)
        let inspection=try Desk().display(["op":"inspect_html","html":"<button>点按</button><script>ok()</script><img src=\"https://example.invalid/a.png\">"],service:Provider(),access:nil,source:0)
        precondition(inspection["interactive_controls"] as? Int==1 && inspection["inline_script"] as? Bool==true && inspection["external_resources"] as? Int==1)
        let storage=URL(fileURLWithPath:ProcessInfo.processInfo.environment["ORDINX_TEST_STORAGE"]!).appendingPathComponent("history-check")
        let service=Provider(address:"http://127.0.0.1:9001",model:"history-check")
        let space=Space(storage)
        let saved=try space.shelf.save(Kept(kind:.page,title:"合成工具",body:"<button>合成</button>",origin:"probe",program:"function handle(){return true}"))
        let record=Programs.shared.directory(saved,space.shelf).appendingPathComponent("fixture.event")
        try FileManager.default.createDirectory(at:record.deletingLastPathComponent(),withIntermediateDirectories:true)
        try encoded(["status":"HTTP 403","action":"read","time":1.0]).write(to:record)
        let grant=Access(recipient:try Recipient(service));var configured=grant;configured.items=[saved.id]
        try space.authorize(configured)
        let history=try space.perform(["op":"history","id":saved.address],accessID:space.grant(service)!.id,recipient:grant.recipient,places:[])
        precondition((history["events"] as? [Object])?.first?["status"] as? String=="HTTP 403")
        let args=CommandLine.arguments
        print("Reply: panel checks");fflush(stdout)
        if args.last=="first"{try await checkPanels()}
        let url=URL(fileURLWithPath:args[1])
        let provider=Provider(address:"http://127.0.0.1:"+args[2],model:"sample",key:"TEST",account:UUID(uuidString:"ba31b57d-74f3-41ce-b0d1-58551a46d088")!)
        let d=Desk()
        d.provider=provider
        print("Reply: project visit");fflush(stdout)
        try await d.visit(url)
        @MainActor func ask(_ text:String)async throws{
            d.goal=text
            d.send()
            while d.locked{try await Task.sleep(nanoseconds:20_000_000)}
            if let error=d.error{throw Problem(error)}
            guard d.runReceipt?["stop"] is NSNull else{throw Problem("missing successful receipt")}
        }
        @MainActor func checkAccessRow()throws->Line{
            let lines=d.transcript
            guard let i=lines.firstIndex(where:{$0.result?.id==2}), i+1<lines.count else{throw Problem("missing candidate")}
            let row=lines[i+1]
            precondition(row.accessReason=="布局需经本人允许" && row.turn==2)
            precondition(d.matchesRequest(row) && d.pendingAccess?.id==row.id)
            precondition(lines.filter{$0.accessReason != nil}.count==1)
            return row
        }
        if args[3]=="first"{
            try await ask("试一版")
            precondition(d.inputVersion==1 && d.selected==0 && d.base==0)
            var live=false
            let observation=d.$messages.sink{lines in
                if d.engine != nil && lines.contains(where:{$0.accessReason != nil}) {live=true}
            }
            try await ask("检查显示，再接着改")
            observation.cancel()
            precondition(live)
            let request=try checkAccessRow()
            precondition(d.base==0 && d.inputVersion==2 && d.candidate?.inputVersion==1)
            try await ask("说明一下")
            precondition(d.base==0 && d.inputVersion==2 && d.versions.first?.state=="conversation")
            precondition(d.messages.contains{$0.accessReason != nil} && d.space.grant(provider)==nil)
            let other=Provider(address:provider.address,model:provider.model,key:"other")
            d.provider=other
            precondition(d.inputVersion==0 && d.pendingAccess==nil && !d.matchesRequest(request))
            d.showAccess(request)
            precondition(d.accessEditor==nil && d.error != nil)
            d.error=nil
            d.provider=provider
            precondition(d.inputVersion==2)
            d.showAccess()
            precondition(d.accessEditor?.recipient.account==provider.account && d.accessContext==request.accessReason)
            precondition(d.space.grant(provider)==nil && d.pendingAccess==nil)
            d.accessEditor=nil
            try d.remember()
            print("preview, candidate lineage and account isolation passed")
        }else{
            precondition(d.inputVersion==2 && d.base==0)
            let request=try checkAccessRow()
            d.showAccess(request)
            precondition(d.accessContext==request.accessReason && d.accessEditor?.any==false)
            d.accessEditor=nil
            try await ask("跨重启续做")
            precondition(d.inputVersion==4 && d.base==0)
            d.browse(4);try await d.waitForBrowse()
            d.browse(0);try await d.waitForBrowse()
            try await ask("另起一版")
            precondition(d.base==0 && d.inputVersion==5 && d.candidate?.inputVersion==0)
            print("restart and explicit switch back passed")
        }
    }
}
