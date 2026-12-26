import SwiftUI
import WebKit

@main struct OnlineProbe {
    @MainActor static func main() async throws {
        let args=CommandLine.arguments
        let root=URL(fileURLWithPath:args[1]),origin="http://127.0.0.1:"+args[2]
        print("Online: desk");fflush(stdout)
        let d=Desk()
        let programs=Programs.shared
        defer{programs.stopAll()}
        if args[3]=="restart"{
            let item=try d.shelf.heads().first!
            await programs.resumeScheduled(d.shelf)
            precondition(programs.status[item.address]=="运行中")
            try await Task.sleep(nanoseconds:10_700_000_000)
            let ticks=programs.history(item,d.shelf)
            precondition(ticks.contains{$0["action"] as? String=="tick" && $0["status"] as? String=="已返回"})
            let reply=try await programs.invoke(item,d.shelf,action:"count",input:1)
            print("persistent result",reply);fflush(stdout)
            precondition(reply as? Int==2)
            let history=programs.history(item,d.shelf)
            precondition(history.count>=2)
            var newer=item
            newer.body+="<!-- changed -->"
            newer=try d.shelf.save(newer)
            precondition(!programs.enabled(newer,d.shelf) && !programs.enabled(item,d.shelf))
            try programs.disable(item,d.shelf)
            print("restart, stale grant and stop passed")
            return
        }
        print("Online: project load");fflush(stdout)
        try d.load(root)
        d.provider=Provider(address:origin,model:"test",key:"TEST-ONLY")
        d.online.searchBase=origin+"/search"
        precondition(!d.online.writes)
        d.online.writes=true
        d.goal="search and build"
        print("Online: web turn");fflush(stdout)
        d.send()
        while d.locked{try await Task.sleep(nanoseconds:40_000_000)}
        print(d.messages.map{$0.body},d.error ?? "");fflush(stdout)
        guard let v=d.candidate else{throw Problem("no candidate")}
        d.browse(v.id);try await d.waitForBrowse()
        d.browse(d.selected,name:"lookup.html");try await d.waitForBrowse()
        guard let code=v.pairedScript(d.filename) else{throw Problem("missing program")}
        precondition(!d.online.writes && !d.online.profile && !d.online.sessionActive)
        let bytes=try Data(contentsOf:v.files.appendingPathComponent("report.bin"))
        precondition(bytes==Data([0,255,1,2,3]))
        d.keepCandidate(v,name:"lookup.html");try await d.waitForBrowse()
        guard let proposed=d.saving,proposed.program==code else{throw Problem("missing install proposal")}
        try d.remember()
        let logs=try Activity.load(d.recent).0
        precondition(logs.first?.network.count==6 && logs.first?.network.first?.contains("材料 + 例子")==true)
        let item=try d.shelf.save(proposed)
        let page=PageChoice()
        let host=NSHostingView(rootView:Presentation(html:item.body,choice:page,target:ButtonTarget(item:item,shelf:d.shelf)))
        let win=NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:400),styleMask:[.borderless],backing:.buffered,defer:false)
        win.contentView=host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds:550_000_000)
        guard let web=page.web else{throw Problem("no page")}
        let denied=try? await programs.invoke(item,d.shelf,action:"count",input:1)
        precondition(denied==nil)
        try await programs.activate(item,d.shelf,sites:"")
        let bad=try? await programs.invoke(item,d.shelf,action:"fetch",input:1)
        precondition(bad==nil)
        try await programs.activate(item,d.shelf,sites:origin,interval:10)
        _=try await web.evaluateJavaScript("document.querySelector('button').click();true")
        try await Task.sleep(nanoseconds:200_000_000)
        let synthetic=try await web.evaluateJavaScript("document.querySelector('output').textContent")
        precondition(synthetic as? String=="untouched")
        print("pregrant, unauthorized network and synthetic click blocked");fflush(stdout)
        win.setFrameOrigin(NSPoint(x:-10000,y:-10000))
        win.orderFrontRegardless()
        win.makeFirstResponder(web)
        try await Task.sleep(nanoseconds:450_000_000)
        let probe=try await web.evaluateJavaScript("window.seen=[];document.addEventListener('click',e=>seen.push([e.isTrusted,e.target.tagName]));[innerWidth,innerHeight,document.elementFromPoint(50,36).tagName,typeof window.webkit]")
        let pt=web.convert(NSPoint(x:50,y:web.isFlipped ? 36:web.frame.height-36),to:nil)
        print("Offscreen WebKit",String(describing:probe));fflush(stdout)
        for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
            let event=NSEvent.mouseEvent(with:type,location:pt,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:win.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            if type == .leftMouseDown{web.mouseDown(with:event)}else{web.mouseUp(with:event)}
            try await Task.sleep(nanoseconds:80_000_000)
        }
        try await Task.sleep(nanoseconds:700_000_000)
        let output=try await web.evaluateJavaScript("document.querySelector('output').textContent")
        print("WebKit click result",String(describing:output),programs.status);fflush(stdout)
        precondition(output as? String=="41")
        let receipts=programs.history(item,d.shelf)
        precondition(receipts.contains{($0["sites"] as? [String])?.contains("GET "+origin+" · HTTP 200")==true})
        let answer=try await programs.invoke(item,d.shelf,action:"count",input:1)
        precondition(answer as? Int==1)
        programs.stop(item)
        let webTools=Online()
        try webTools.begin(root:root,storage:d.storage)
        _=try await webTools.perform(["op":"open","url":origin+"/article"])
        let forbidden=try? await webTools.perform(["op":"handoff","text":"只读"])
        precondition(forbidden==nil && !webTools.manual)
        let deniedPost=try? await webTools.perform(["op":"request","method":"POST","url":origin+"/write"])
        precondition(deniedPost==nil)
        webTools.writes=true
        try webTools.begin(root:root,storage:d.storage)
        _=try await webTools.perform(["op":"open","url":origin+"/article"])
        let takeover=Task {try await webTools.perform(["op":"handoff","text":"请接手"])}
        try await Task.sleep(nanoseconds:150_000_000)
        precondition(webTools.manual && webTools.viewing)
        let read=try? await webTools.perform(["op":"read"])
        precondition(read==nil)
        webTools.handBack()
        _=try await takeover.value
        webTools.endTurn()
        let revoked=try? await webTools.perform(["op":"open","url":origin])
        precondition(revoked==nil)
        print("search, browser interaction, HTTP, download, live action and browser stop passed")
    }
}
