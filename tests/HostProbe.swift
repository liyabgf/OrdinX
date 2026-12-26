import SwiftUI
@main struct HostProbe {
 @MainActor static func main()async throws{
    let args=CommandLine.arguments
    #if HOST_AX
    if args.contains("--child"){try await ComputerUIProbe.main();return}
    #endif
    let root=URL(fileURLWithPath:args[1])
    let mode=args.count>3 ? args[3]:"agent"
    _=NSApplication.shared.setActivationPolicy(.prohibited)
    let classic=Desk(),rooms=Rooms(classic)
    if mode=="launch" {
        let host=OwnerHost(rooms:rooms,defaults:UserDefaults(suiteName:"probe."+UUID().uuidString)!)
        let event=Notification(name:NSApplication.didFinishLaunchingNotification)
        host.applicationDidFinishLaunching(event)
        await host.projectLoad?.value
        precondition(!rooms.classicDeferred && host.projectLink.connected && visible("OrdinX")==nil && visible("和我说话")==nil)
        host.disconnectProject()
        openFromMenu(host)
        precondition(!host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:true))
        precondition(host.projectLink.connected && visible("OrdinX")==nil)
        host.talk()
        precondition(visible("和我说话")==nil)
        host.disconnectProject()
        precondition(!host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false))
        precondition(host.projectLink.connected && visible("OrdinX")==nil && visible("和我说话")==nil)
        host.disconnectProject()
        try await verifyClassicBrowsing(host,root)
        precondition(host.applicationShouldTerminate(NSApp) == .terminateNow)
        host.applicationWillTerminate(event)
        print("normal launch / OX menu / Dock reopen passed")
        try await verifyRendering()
        return
    }
    if mode.hasPrefix("rescue-") {
        try await rescue(rooms,root,args[2],mode)
        return
    }
    rooms.startAgent(.safe)
    if mode=="permissions" || mode.hasPrefix("upgrade-") {try await permissionsProbe(rooms,root,"http://127.0.0.1:"+args[2],mode);return}
    let a=rooms.directDesk
    precondition(a !== classic && a.root==nil && rooms.space.loop==nil)
    if mode=="check-stop" {
        let badID=UUID()
        let bad=a.directHome.appendingPathComponent("Recovery/"+badID.uuidString+".json")
        let damaged=Data("incomplete".utf8)
        try damaged.write(to:bad)
        let records=try await a.reviews()
        precondition(a.pendingRecovery && records.count==2 && records[0].flight?.goal=="after-tool")
        precondition(records[0].status.contains("已停止") && a.dialogue.isEmpty && a.direct.text.isEmpty)
        precondition(records[1].id==badID && records[1].flight==nil && records[1].answer==nil)
        try a.dismissReview(records[0])
        precondition(a.pendingRecovery)
        try a.dismissReview(records[1])
        let retained=try Data(contentsOf:bad.appendingPathExtension("unreadable"))
        precondition(retained==damaged)
        precondition(!a.pendingRecovery)
        return
    }
    if mode=="draft" {
        a.editDirect("一直在这里")
        _exit(0)
    }
    if mode=="restore" {
        precondition(a.direct.text=="一直在这里" && a.direct.target==nil)
        do{try a.submitDirect(a.directTarget);preconditionFailure()}catch{}
        a.editDirect("")
        _exit(0)
    }
    if mode=="cleared" {precondition(a.direct.text.isEmpty);return}
    if mode=="reopen" {
        precondition(a.direct.text=="待续" && a.root==nil && a.messages.last?.body=="received")
        precondition(a.provider.modelID=="local-fixture" && a.agentGrant != nil)
        let saved=try a.space.agentControl("read",["name":"START.md"])
        precondition(saved["text"] as? String=="agent-home-fixture")
        return
    }
    var original=Provider(address:"http://127.0.0.1:"+args[2],anonymous:true)
    if mode=="agent" {
        let ids=try await original.fetchModels()
        precondition(ids==["local-fixture","z-test"] && original.model.isEmpty)
        let host=original.address
        let key="test-catalog-key"
        let remote=Provider(address:host+"/proxy/v1/chat/completions/",key:key)
        let other=try await remote.fetchModels()
        precondition(other==ids)
        precondition((try? Provider().modelsEndpoint())==nil)
        precondition((try? Provider(address:host+"/custom").modelsEndpoint())==nil)
        for (path,reason) in [("redirect","跳转"),("denied","401"),("empty","未找到")] {
            let p=Provider(address:host+"/"+path+"/chat/completions",key:key)
            do{_=try await p.fetchModels();preconditionFailure()}
            catch let error as Problem {
                precondition(error.localizedDescription.contains(reason) && !error.localizedDescription.contains(key))
            }
        }
        original.model=ids[0]
        print("model discovery / proxy / redirect / denial / empty list passed")
    }else{original.model="local-fixture"}
    a.provider=original
    if mode=="agent" {
        try await rooms.activateProjects(openLast:false)
        try classic.load(root)
        classic.goal="PRIVATE-CLASSIC"
        classic.provider=Provider(address:original.address,model:"PRIVATE-MODEL")
        try a.space.keep(original,nickname:"local")
        try a.rememberModel()
        try a.space.setAgentAccess(Recipient(original),enabled:true,direct:true)
        _=try a.space.agentControl("save",["name":"START.md","base":0,"text":"agent-home-fixture"])
        let panel=NSHostingView(rootView:AgentPanel(desk:a,space:a.space))
        panel.layoutSubtreeIfNeeded()
        let empty:()->Void={}
        let settings=NSHostingView(rootView:OwnerModel(rooms:rooms,desk:a,close:empty))
        settings.layoutSubtreeIfNeeded()
        let access=NSHostingView(rootView:OwnerAccess(rooms:rooms))
        access.layoutSubtreeIfNeeded()
        let view=NSHostingView(rootView:DirectWindow(rooms:rooms,model:empty,access:empty,resume:empty))
        view.layoutSubtreeIfNeeded()
        precondition(classic.provider.model=="PRIVATE-MODEL")
        do{try classic.submitDirect(classic.directTarget);preconditionFailure()}catch{}
    }
    a.editDirect(mode)
    try a.submitDirect(a.directTarget)
    while a.locked && !a.phase.contains("秒后自动重试"){try await Task.sleep(for:.milliseconds(15))}
    guard a.locked else{throw Problem(a.error ?? a.messages.last?.body ?? "no delay")}
    if mode=="change" {a.provider=Provider(address:original.address,model:"local-fixture")}
    if mode=="grant" {try a.space.authorize(Access(recipient:Recipient(original),directOnly:true,works:true))}
    if mode=="cancel" || mode=="after-tool" {
        let panel=try PanelSession(a)
        let old=try panel.snapshot()
        try a.stopDirect(a.directTarget)
        let stopping=try panel.snapshot()
        precondition(a.finishing && stopping.running && stopping.restriction != nil)
        let late=try panel.send(PanelSend(event:UUID(),offer:old.offer,text:"late"))
        precondition(!late.accepted && a.waiting.isEmpty)
    }
    if mode=="agent" {
        let run=a.directTarget
        try await rooms.change()
        precondition(rooms.directDesk===a && a.directTarget==run && a.root==nil)
        a.editDirect("one-note")
        try a.submitDirect(run)
        a.editDirect("待续")
        try await rooms.change(to:root)
        precondition(rooms.directDesk===a && rooms.active.goal=="PRIVATE-CLASSIC")
    }
    while a.locked {try await Task.sleep(for:.milliseconds(15))}
    print(mode,a.messages.last?.body ?? "no answer",a.error ?? "");fflush(stdout)
    precondition(!rooms.inProgress && a.root==nil && a.versions.isEmpty && a.recent.isEmpty)
    if mode=="agent" {
        precondition(a.runReceipt?["state"] as? String=="conversation")
        precondition(a.messages.last?.body=="received" && a.direct.text=="待续")
        precondition(a.messages.filter{$0.body=="one-note"}.count==1)
        precondition(a.runReceipt?["agent_space"] != nil)
        do{try a.submitDirect(a.directTarget);preconditionFailure()}catch{}
    }else{
        precondition(a.runReceipt?["state"] as? String=="stopped")
        if mode=="after-tool" || mode=="cancel" {
            let attempted=mode=="after-tool"
            precondition(a.pendingRecovery==attempted && a.direct.text.isEmpty)
            precondition(a.messages.last?.body.contains("恢复")==attempted)
            let panel=try PanelSession(a).snapshot()
            precondition(!a.finishing && !panel.running && panel.status.contains("已停止"))
            precondition(panel.status.contains("重试前")==attempted && (panel.restriction != nil)==attempted)
        }else{precondition(a.direct.text==mode && a.direct.target==nil)}
        if mode=="change" || mode=="grant" {precondition(a.messages.contains{$0.body.contains("账户或授权已改变")})}
        if mode=="limit" {precondition(a.messages.contains{$0.body.contains("重试 4 次")})}
    }
 }
 @MainActor static func visible(_ title:String)->NSWindow?{
    NSApp.windows.first{$0.title==title && $0.isVisible}
 }
 @MainActor static func openFromMenu(_ host:OwnerHost){
    let name="和我说话"
    precondition(!NSApp.mainMenu!.items.contains{$0.submenu?.item(withTitle:name) != nil})
    let menu=host.statusMenuForProbe!
    let index=menu.indexOfItem(withTitle:name)
    precondition(index>=0)
    menu.performActionForItem(at:index)
    let chat=visible(name)!
    precondition(chat.isExcludedFromWindowsMenu && !chat.styleMask.contains(.miniaturizable))
    precondition(!chat.styleMask.contains(.closable) && chat.standardWindowButton(.closeButton)?.isHidden != false)
    precondition(chat.collectionBehavior.contains(.canJoinAllSpaces) && chat.collectionBehavior.contains(.fullScreenAuxiliary))
 }
 @MainActor static func rescue(_ rooms:Rooms,_ root:URL,_ port:String,_ mode:String)async throws{
    let d=rooms.directDesk
    let library=d.storage.appendingPathComponent("library.json")
    let before=try Data(contentsOf:library)
    let defaults=UserDefaults(suiteName:"probe."+UUID().uuidString)!
    defaults.set(true,forKey:"OrdinX.unclean")
    defaults.set(true,forKey:"OrdinX.paused")
    let host=OwnerHost(rooms:rooms,defaults:defaults)
    let event=Notification(name:NSApplication.didFinishLaunchingNotification)
    host.applicationDidFinishLaunching(event)
    precondition(rooms.classicDeferred && rooms.active.root==nil && rooms.active.recent.isEmpty && rooms.active.error==nil)
    precondition(!d.canTalk && rooms.space.loop==nil)
    let safe="OrdinX · 安全启动"
    precondition(visible(safe) != nil && visible("和我说话")==nil)
    visible(safe)?.close()
    precondition(!host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false))
    precondition(visible(safe) != nil && visible("和我说话")==nil && visible("OrdinX")==nil)
    openFromMenu(host)
    visible("和我说话")?.close()
    precondition(!host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:true))
    precondition(visible("和我说话")==nil && rooms.classicDeferred && rooms.active.recent.isEmpty)
    let view=NSHostingView(rootView:RecoveryView(desk:d));view.layoutSubtreeIfNeeded()
    if mode=="rescue-damaged" {
        do{_=try RecoveryReader.index(d.storage);preconditionFailure()}catch{}
        precondition(host.applicationShouldTerminate(NSApp) == .terminateNow)
        let after=try Data(contentsOf:library);precondition(after==before)
        host.applicationWillTerminate(event)
        precondition(defaults.bool(forKey:"OrdinX.deferClassic"))
        return
    }
    let index=try RecoveryReader.index(d.storage)
    let place=index.places[0]
    let review=try RecoveryReader.preview(place)
    precondition(review.goal=="PRIVATE-GOAL" && place.input=="PRIVATE-DRAFT")
    let saved=try await d.reviews()
    if mode=="rescue-start" {
        precondition(review.answer==nil && review.status.contains("未知"))
        rooms.allowDirectOnly()
        d.provider=Provider(address:"http://127.0.0.1:"+port,model:"local-fixture",anonymous:true)
        d.editDirect("crash-here")
        try d.submitDirect(d.directTarget)
        d.editDirect("note-before-exit")
        try d.submitDirect(d.directTarget)
        precondition(d.direct.text.isEmpty && d.flight != nil)
        _exit(0)
    }
    precondition(saved.count==1 && d.pendingRecovery && saved[0].flight?.goal=="crash-here")
    precondition(saved[0].flight?.notes==["note-before-exit"])
    if mode=="rescue-mismatch" {
        precondition(saved[0].answer==nil && saved[0].status.contains("未知"))
        return
    }
    precondition(saved[0].answer=="recovered reply" && d.dialogue.isEmpty)
    precondition(review.answer=="PRIVATE-ANSWER" && review.status.contains("候选"))
    try d.dismissReview(saved[0])
    precondition(!d.pendingRecovery)
    d.editDirect("keep this")
    do{try d.stageOutline(review);preconditionFailure()}catch{}
    precondition(d.direct.text=="keep this")
    d.editDirect("")
    try d.stageOutline(review)
    precondition(!d.direct.text.contains("PRIVATE-") && d.direct.target==nil)
    do{try d.submitDirect(d.directTarget);preconditionFailure()}catch{}
    d.editDirect("")
    let model=Provider(address:"http://127.0.0.1:"+port,model:"local-fixture",anonymous:true)
    d.provider=model
    let who=model.account
    d.dialogue=[DirectLine(role:"user",text:"PRIVATE-GRANT",account:who,access:UUID(),agent:nil)]
    for i in 0..<16 {d.dialogue.append(DirectLine(role:i%2==0 ? "user":"assistant",text:"line-"+String(i),account:who,access:nil,agent:nil))}
    do{try d.reference(0);preconditionFailure()}catch{}
    try d.reference(1)
    d.provider=Provider()
    do{_=try d.previousDirect(d.directTarget);preconditionFailure()}catch{}
    d.provider=model
    rooms.allowDirectOnly()
    precondition(d.canTalk && !rooms.active.canTalk && rooms.space.loop==nil)
    d.editDirect("explicit-send")
    try d.submitDirect(d.directTarget)
    while d.locked {try await Task.sleep(for:.milliseconds(10))}
    precondition(d.messages.last?.body=="rescued" && d.directReference==nil && !d.pendingRecovery)
    rooms.pause()
    precondition(!d.canTalk && rooms.space.loop==nil)
    try rooms.active.remember()
    let after=try Data(contentsOf:library);precondition(before==after)
    let space=rooms.space
    host.blankClassic()
    await host.projectLoad?.value
    precondition(visible(safe)==nil && host.projectLink.connected && visible("OrdinX")==nil && visible("和我说话")==nil)
    host.disconnectProject()
    precondition(!host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false))
    precondition(host.projectLink.connected && visible("OrdinX")==nil && visible("和我说话")==nil)
    precondition(!rooms.classicDeferred && rooms.active.root==nil && rooms.active.recent.count==1)
    precondition(rooms.space===space && rooms.directDesk===d && rooms.space.loop==nil)
 }
}

// Exercise the actual Classic scroll view in a synthetic, off-screen window.
@MainActor private func verifyRendering()async throws {
    let d=Desk()
    let view=NSHostingView(rootView:TranscriptScroll(stream:d.stream).environmentObject(d))
    let win=NSWindow(contentRect:NSRect(x:0,y:0,width:810,height:600),styleMask:[.borderless],backing:.buffered,defer:false)
    win.contentView=view
    defer{ProjectIO.rendering.isSuspended=false;withExtendedLifetime(win){}}
    func all(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap{all($0)}}
    func wait(_ check:()->Bool)async throws {
        for _ in 0..<100 {
            view.layoutSubtreeIfNeeded()
            if check(){return}
            try await Task.sleep(for:.milliseconds(20))
        }
        throw Problem("Classic render did not progress")
    }
    func visible(_ value:String)->Bool {
        all(view).compactMap{$0 as? NSTextView}.contains{$0.string.contains(value)}
    }
    d.messages=[Line("OrdinX","**alpha**")];try await wait{visible("alpha")}
    ProjectIO.rendering.isSuspended=true
    d.messages=[Line("OrdinX","beta")];try await wait{ProjectIO.rendering.operationCount>0}
    d.messages=[Line("OrdinX","final *value*")];try await wait{ProjectIO.rendering.operationCount>1}
    ProjectIO.rendering.isSuspended=false
    try await wait{visible("final value")}
    precondition(!visible("beta"))
    print("Classic transcript: frozen parser, superseded render, latest Markdown visible")
}

// Keep the real full-size Classic window alive alongside the native controls.
@MainActor private func verifyClassicBrowsing(_ host:OwnerHost,_ folder:URL)async throws {
    let source=folder.appendingPathComponent("origin"),root=folder.appendingPathComponent("project")
    try await ProjectIO.run{_ in
        try FileManager.default.createDirectory(at:source,withIntermediateDirectories:false)
        try Data("current text".utf8).write(to:source.appendingPathComponent("a.txt"))
        try Data(repeating:65,count:2_097_152).write(to:source.appendingPathComponent("big.txt"))
        _=try Core.call(["init",source.path,root.path])
    }
    try await host.rooms.change(to:root)
    let d=host.rooms.active,queue=ProjectIO.browsing
    let classic=NSWindow(contentViewController:NSHostingController(rootView:RoomWindow(rooms:host.rooms)))
    classic.setContentSize(NSSize(width:1180,height:780));classic.orderFront(nil)
    defer{classic.orderOut(nil)}
    guard d.filename=="a.txt" else{throw Problem("missing Classic editor")}
    defer{queue.isSuspended=false}
    queue.isSuspended=true
    d.browse(0,name:"big.txt")
    for _ in 0..<100 where queue.operationCount==0 {try await Task.sleep(for:.milliseconds(10))}
    precondition(queue.operationCount>0 && d.text=="current text")
    host.model();host.access();host.talk()
    precondition(HostProbe.visible("模型设置") != nil && HostProbe.visible("权限与访问") != nil && HostProbe.visible("和我说话") != nil)
    host.talk();HostProbe.visible("模型设置")?.close();HostProbe.visible("权限与访问")?.close()
    queue.isSuspended=false
    try await d.waitForBrowse()
    precondition(d.text.utf8.count==2_097_152 && !d.dirty)
    func editors(_ v:NSView)->[NSTextView]{(v as? NSTextView).map{[$0]} ?? v.subviews.flatMap{editors($0)}}
    guard let view=classic.contentView else{throw Problem("missing editor window")}
    for _ in 0..<12 {
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for:.milliseconds(20))
    }
    precondition(!editors(view).contains{$0.isEditable && $0.string.utf8.count>ProjectTextPage.automaticLayout})
    d.browse(0,name:"a.txt");try await d.waitForBrowse()
    precondition(d.text=="current text" && d.error==nil && classic.isVisible)
    print("Classic window: owner controls available during frozen file read, 2 MiB selection and switch back passed")
}
