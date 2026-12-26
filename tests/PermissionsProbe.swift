import SwiftUI

@MainActor func permissionsProbe(_ rooms:Rooms,_ root:URL,_ origin:String,_ mode:String)async throws {
    let d=rooms.active, space=rooms.space
    let local=Provider(address:origin,model:"local-fixture",anonymous:true)
    let cloud=Provider(address:origin+"/cloud/model",model:"cloud",anonymous:true)
    if mode.hasPrefix("upgrade-") {
        let held=mode=="upgrade-off" || mode=="upgrade-damaged"
        let manager=Programs.shared
        let app=try space.shelf.heads().first{$0.title=="tick"}!
        let job=space.state.jobs[0]
        precondition(!d.computerEnabled && job.paused==held && job.remaining==1)
        precondition(manager.permission(app,space.shelf)?.needsReview==held)
        precondition(manager.enabled(app,space.shelf) != held)
        if held {
            try rooms.resume()
            defer{rooms.stopBackground()}
            await manager.resumeScheduled(space.shelf)
            space.poll(now:Date().addingTimeInterval(3600))
            precondition(space.working.isEmpty && space.state.jobs[0].remaining==1)
            precondition(manager.status[app.address]?.contains("已暂停")==true)
            do{_=try await manager.invoke(app,space.shelf,action:"tick",input:NSNull());preconditionFailure()}
            catch{precondition(error.localizedDescription.contains("请先核对"))}
            var original=cloud
            original.account=job.recipient.account!
            try space.resume(job.id,provider:original)
            try space.addJob("new",provider:original,minutes:1,count:1,calls:1,online:true,folderID:nil,path:"")
            let reopened=Space(space.folder)
            precondition(reopened.state.jobs.count==2 && reopened.state.jobs.allSatisfy{!$0.paused && $0.networkReviewed==true})
        }
        print(mode,"passed")
        return
    }
    try await rooms.activateProjects(openLast:false)
    try d.load(root);d.provider=local
    let item=try space.shelf.save(Kept(kind:.text,title:"账单",body:"synthetic-42",origin:"owner"))
    let route=try ServiceRoute(title:"service",url:origin+"/service",method:"GET",header:"Bearer")
    try space.connect(route,key:"FIXTURE")
    func run(_ name:String)async throws {
        d.goal=name;d.send()
        guard d.engine != nil else{throw Problem(d.error ?? "no engine")}
        while d.locked {
            if let prompt=d.scopePrompt {
                let view=NSHostingView(rootView:ScopeCard(desk:d,prompt:prompt));view.layoutSubtreeIfNeeded()
                if name=="cancel" {d.stop()}
                else if name=="reject" {d.resolveScope(prompt)}
                else{d.resolveScope(prompt,prompt.choices.first,project:name=="project" || name=="service")}
            }
            try await Task.sleep(for:.milliseconds(15))
        }
        if name != "cancel" && d.messages.last?.body != "ok" {throw Problem(d.error ?? d.messages.last?.body ?? "no result")}
        precondition(d.turnScopes.isEmpty && d.scopePrompt==nil)
    }
    try await run("once");try await run("expired");try await run("reject");try await run("cancel")
    precondition(space.projectGrants.isEmpty)
    try await run("project")
    let grant=space.projectGrants.first!
    let scope=try ProjectScope(space,root,local)
    let restored=Space(d.storage)
    let body=try restored.validate(restored.projectGrants.first!,scope:scope,input:NSNull())
    precondition(body==item.body)
    for other in [try ProjectScope(space,root.deletingLastPathComponent().appendingPathComponent("B"),local),try ProjectScope(space,root,cloud)] {
        do{_=try space.validate(grant,scope:other,input:NSNull());preconditionFailure()}catch{}
    }
    try await run("reuse")
    try space.revokeScoped(grant.id)
    try await run("revoked")
    try await run("single")
    precondition(space.projectGrants.isEmpty)
    try await run("service")
    try await run("joint")
    let app=try space.shelf.save(Kept(kind:.page,title:"tick",body:"a",origin:"test",program:"function handle(){return 1}"))
    let manager=Programs.shared,dir=manager.directory(app,space.shelf)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    try space.authorize(Access(recipient:Recipient(cloud),works:true))
    try space.addJob("timer",provider:cloud,minutes:1,count:1,calls:1,online:true,folderID:nil,path:"")
    try rooms.resume()
    defer{rooms.stopBackground()}
    let direct=rooms.directDesk
    direct.provider=cloud
    d.provider=cloud
    let recipient=try Recipient(cloud)
    precondition(space.grant(cloud,direct:true)==nil && space.grant(cloud) != nil)
    try space.authorize(Access(recipient:recipient,directOnly:true,decisions:true))
    precondition(space.grant(cloud,direct:true)?.works==false && space.grant(cloud)?.decisions==false)
    try space.authorize(Access(recipient:recipient,directOnly:true))
    precondition(space.grant(cloud,direct:true)==nil && space.grant(cloud) != nil && !space.state.jobs[0].paused)
    try d.allowFullAccess(for:recipient)
    let first=d.fullAccessID
    precondition(first != nil && direct.fullAccessID==first)
    let reload=try AgentHome.read()
    precondition(reload.fullAccess==first)
    d.goal="cloud-retry";d.send()
    while d.locked && !d.phase.contains("秒后自动重试") {try await Task.sleep(for:.milliseconds(15))}
    precondition(d.locked && d.online.sessionActive && d.computerEnabled && !direct.online.sessionActive)
    let fetched=try await d.online.perform(["op":"request","url":origin+"/web"])
    precondition(fetched["status"] as? Int==200)
    let denied=try? await d.online.perform(["op":"request","url":origin+"/web","method":"POST"])
    precondition(denied==nil)
    d.online.endTurn()
    let ended=try? await d.online.perform(["op":"request","url":origin+"/web"])
    precondition(ended==nil && !d.online.sessionActive && d.locked)
    _=try await local.reply([:],automaticRetry:false,onRetry:{_ in},onText:{_ in})
    while d.locked {try await Task.sleep(for:.milliseconds(20))}
    guard d.messages.last?.body=="ok" else{throw Problem(d.error ?? d.messages.last?.body ?? "retry failed")}
    try await run("mac-run")
    try await run("mac-stale")
    do {
        _=try await ComputerTool().perform(["op":"move","x":0,"y":0],check:{})
        preconditionFailure("pointer accepted without screenshot")
    }catch{precondition(error.localizedDescription.contains("截图") || error.localizedDescription.contains("辅助功能"))}
    #if HOST_AX
    guard ComputerAccess.canControl else{throw Problem("live AX requires existing permission")}
    try await ComputerUIProbe.withFixture {child in
        try await run("mac-ax")
        d.goal="mac-wait";d.send()
        let waiting=Desk.activity("computer",op:"wait_until")
        let limit=ContinuousClock.now.advanced(by:.seconds(6))
        while d.locked && d.phase != waiting && ContinuousClock.now<limit {try await Task.sleep(for:.milliseconds(20))}
        guard d.locked && d.phase==waiting else{throw Problem("mac-wait did not reach wait_until: \(d.phase)")}
        try await Task.sleep(for:.milliseconds(250))
        direct.revokeFullAccess()
        while d.locked {try await Task.sleep(for:.milliseconds(20))}
        precondition(!d.computerEnabled && d.runReceipt?["state"] as? String=="stopped")
        print("live AX through host / loopback model / cross-entry revoke passed")
    }
    try d.allowFullAccess(for:recipient)
    #endif
    let kit=Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("DevelopmentKit/bin")
    try FileManager.default.createDirectory(at:kit,withIntermediateDirectories:true)
    // Synthetic executable marker: exercise the paired tool offer, not the compiler.
    try FileManager.default.createSymbolicLink(atPath:kit.appendingPathComponent("cargo").path,withDestinationPath:"/usr/bin/true")
    try await run("mac-kit")
    d.revokeFullAccess()
    try await run("no-mac")
    try direct.allowFullAccess(for:recipient)
    direct.editDirect("mac-kit")
    try direct.submitDirect(direct.directTarget)
    while direct.locked {try await Task.sleep(for:.milliseconds(20))}
    precondition(direct.messages.last?.body=="ok" && direct.computerEnabled)
    direct.provider=local
    precondition(direct.computerEnabled && direct.fullAccessID==d.fullAccessID && d.fullAccessID != first)
    direct.revokeFullAccess()
    precondition(!d.computerEnabled)
    precondition(!d.online.sessionActive && !direct.online.sessionActive)
    let ephemeral=Desk()
    ephemeral.provider=cloud;ephemeral.temporary=true
    do{try ephemeral.allowFullAccess(for:recipient);preconditionFailure()}catch{}
    ephemeral.temporary=false;ephemeral.background=true
    do{try ephemeral.allowFullAccess(for:recipient);preconditionFailure()}catch{}
    try d.allowFullAccess(for:recipient)
    d.goal="mac-stop";d.send()
    let place=root.deletingLastPathComponent()
    while d.locked && !FileManager.default.fileExists(atPath:place.appendingPathComponent("running").path) {
        try await Task.sleep(for:.milliseconds(20))
    }
    precondition(d.locked)
    direct.revokeFullAccess()
    while d.locked {try await Task.sleep(for:.milliseconds(20))}
    try await Task.sleep(for:.seconds(1.4))
    let outcome:String
    if FileManager.default.fileExists(atPath:place.appendingPathComponent("late").path) {
        // Only a proven OS signal denial may be reported as an unsupported test.
        guard d.error?.contains("系统错误 1）")==true,space.state.log.contains(where:{$0.action=="命令停止未确认" && $0.attention}) else{
            throw Problem("delayed effect without verified EPERM: "+(d.error ?? "no warning"))
        }
        outcome="EPERM"
        print("UNVERIFIED process termination (EPERM); owner-visible denial and attention log passed")
    }else{
        precondition(!space.state.log.contains(where:{$0.action=="命令停止未确认" && $0.attention}))
        outcome="no-delayed-write"
    }
    print("revoke receipt", d.runReceipt?["state"] ?? "missing");fflush(stdout)
    precondition(!d.computerEnabled && d.runReceipt?["state"] as? String=="stopped")
    // Simulate records written by the previous release for cold-start tests.
    try space.change{$0.jobs[0].networkReviewed=nil}
    try JSONEncoder().encode(ProgramGrant(entry:app,origins:[origin],interval:10)).write(to:dir.appendingPathComponent("grant.json"))
    try Data(outcome.utf8).write(to:place.appendingPathComponent("stop-result"),options:.withoutOverwriting)
    print("scoped grants / independent chat and tools / cloud retry / command IO / revoke receipt passed")
}
