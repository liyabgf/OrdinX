import SwiftUI

@main struct ProjectProbe {
    @MainActor static func main()async throws {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let scenario=CommandLine.arguments[1]
        let prefs=UserDefaults(suiteName:"project."+UUID().uuidString)!
        if scenario=="safe" {prefs.set(true,forKey:"OrdinX.unclean")}
        if scenario=="paused" {prefs.set(true,forKey:"OrdinX.paused")}
        let runtime=AgentRuntime(Desk()),event=Notification(name:NSApplication.didFinishLaunchingNotification)
        let host=OwnerHost(rooms:runtime,defaults:prefs),d=runtime.active
        let link=host.projectLink
        link.scenario=scenario
        func visible(_ title:String)->Bool{NSApp.windows.contains{$0.title==title && $0.isVisible}}
        func wait(_ check:()->Bool)async throws {
            for _ in 0..<500 {
                if check(){return}
                try await Task.sleep(for:.milliseconds(20))
            }
            throw Problem("timeout: \(scenario) \(d.phase) \(d.error ?? "")")
        }
        func checkControls(){
            host.model();host.access();host.talk()
            precondition(visible("模型设置") && visible("权限与访问") && visible("和我说话"))
            host.talk()
        }
        if scenario=="interleave" {
            try await verifyProjectIO(host,event,checkControls)
            return
        }
        if scenario=="file-stop" {
            let dir=d.storage.appendingPathComponent("source"),url=d.storage.appendingPathComponent("files-test")
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
            try Data("我改了 📝".utf8).write(to:dir.appendingPathComponent("b.txt"))
            _=try Core.call(["init",dir.path,url.path])
            let place=Place(path:url.path,title:"File",file:"b.txt",base:0,version:0,pane:Pane.split.rawValue,
                            input:"",range:nil,citation:nil,location:try AgentLocation(url))
            let seed=Library(places:[place],address:"",model:"",streaming:false)
            try JSONEncoder().encode(seed).write(to:d.storage.appendingPathComponent("library.json"))
        }
        if scenario=="quiet" || scenario=="direct-panel" || scenario.hasPrefix("template-") && scenario != "template-rescue" && scenario != "template-bare" {host.toggleLaunch()}
        if scenario=="handoff" {
            let provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[2],model:"fixture",streaming:true,anonymous:true)
            try runtime.space.keep(provider,nickname:"local")
            d.provider=provider
            try runtime.space.setAgentAccess(Recipient(provider),enabled:true)
            _=try runtime.space.agentControl("save",["name":"START.md","base":0,"text":"project-home"])
            try d.remember()
            try d.allowFullAccess(for:Recipient(provider))
        }
        host.applicationDidFinishLaunching(event)
        defer {host.applicationWillTerminate(event)}
        if scenario.hasPrefix("template-") {
            let a=runtime.directDesk,p=runtime.directPanel
            if scenario=="template-save" || scenario=="template-grow" {
                a.provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[2],model:"fixture",streaming:true,anonymous:true)
                try runtime.space.keep(a.provider,nickname:"local")
                try a.rememberModel()
                try runtime.space.setAgentAccess(Recipient(a.provider),enabled:true,direct:true)
                _=try runtime.space.agentControl("save",["name":"kept.md","base":0,"text":"retained work"])
                _=try runtime.space.agentControl("save",["name":"ox-panel-broken.json","base":1,"text":"{"])
            }
            let bare = scenario=="template-bare"
            if scenario=="template-rescue" || bare {await host.projectLoad?.value}
            if bare || scenario=="template-regrow" {
                precondition(!a.computerEnabled && a.root==nil && (bare || !runtime.projectsLoaded))
                let prior=["template-grow","template-ok","after-revoke","continued"]
                precondition(a.dialogue.map(\.text)==prior + (bare ? [] : ["template-bare","continued"]))
                precondition(a.dialogue.allSatisfy{$0.account==a.provider.account && $0.agent==a.agentGrant})
                if bare {precondition(a.direct.text=="PRIVATE-escape" && a.direct.target==nil)}
                a.editDirect("")
            }
            checkControls()
            precondition(a.agentGrant != nil && p.process==nil && !link.connected)
            a.editDirect(scenario);try a.submitDirect(a.directTarget)
            try await wait{a.engine==nil}
            guard a.dialogue.last?.text==(bare ? "continued" : "template-ok") else{throw Problem("template session: \(a.error ?? a.dialogue.last?.text ?? "missing")")}
            let retained=try runtime.space.agentControl("read",["name":"kept.md"])
            precondition(retained["text"] as? String=="retained work")
            if bare {
                precondition(p.process==nil && !link.connected);checkControls()
                print("same store without clients: dialogue, draft, settings, retained work passed");return
            }
            if scenario=="template-grow" {
                try await verifyReturnPath(p,a,wait)
                checkControls()
                precondition(host.applicationShouldTerminate(NSApp) == .terminateNow)
                return
            }
            if scenario=="template-regrow" {
                precondition(p.process==nil && !link.connected);checkControls()
                print("zero templates → custom definition → hot edit → zero, retained work:",scenario);return
            }
            if scenario=="template-rescue" {
                precondition(p.process==nil);checkControls()
                print("cold start without either UI client, corrupt template: direct reply and settings passed");return
            }
            let files=try runtime.space.agentControl("list")["files"] as! [String]
            let snapshots=files.filter{$0.hasPrefix("ox-panel-") && !$0.contains("broken")}
            precondition(snapshots.count==(scenario=="template-save" ? 2:3))
            for name in snapshots {
                let text=try runtime.space.agentControl("read",["name":name])["text"] as! String
                let record=try object(Data(text.utf8)),layout=record["layout"] as! Object
                precondition(Set(record.keys)==Set(["format","version","name","purpose","layout"]))
                precondition(Set(layout.keys).isSubset(of:["title","body","values","drawing"]))
                precondition((layout["values"] != nil)==(record["version"] as? Int != 1))
            }
            try await wait{(try? p.handle(["op":"panel_read"],desk:a)["rendered"] as? Bool)==true}
            let current=try p.handle(["op":"panel_read"],desk:a)
            let bad:Object=["title":"bad","body":[["type":"chat"],["type":"chat"]]]
            precondition((try? p.handle(["op":"panel_restore","id":current["id"]!,"input":bad],desk:a))==nil)
            let after=try p.handle(["op":"panel_read"],desk:a)
            precondition(after["id"] as? String==current["id"] as? String)
            p.close();print("verified",scenario);return
        }
        if scenario=="direct-panel" {
            let a=runtime.directDesk,p=runtime.directPanel
            a.provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[2],model:"fixture",streaming:true,anonymous:true)
            try runtime.space.keep(a.provider,nickname:"local")
            a.editDirect("PRIVATE")
            let stale=try PanelSession(a),old=try stale.snapshot()
            let action=PanelSend(event:UUID(),offer:old.offer,text:"never replay")
            p.scenario="direct"
            host.chooseDirectPanel()
            precondition(visible("OrdinX · 接入直连面板") && p.process==nil && !runtime.projectsLoaded)
            host.openDirectPanel()
            let first=p.process!
            try await wait{a.engine != nil}
            let reject=try stale.send(action)
            precondition(!reject.accepted)
            runtime.switchSession(from:d,to:Desk())
            try await wait{p.process==nil && !first.isRunning}
            precondition(first.terminationStatus==0 && a.direct.text=="PRIVATE" && !runtime.projectsLoaded && !link.connected)
            precondition(a.root==nil && a.dialogue.filter{$0.role=="user"}.map(\.text)==["panel-direct"])
            p.scenario="reconnect";host.openDirectPanel()
            let second=p.process!
            try await wait{p.process==nil && !second.isRunning}
            precondition(second.terminationStatus==107)
            p.scenario="";try p.openDirect(a)
            let connected=p.process!
            try a.allowFullAccess(for:Recipient(a.provider))
            let directBinding=try PanelSession(a),prior=try directBinding.snapshot()
            precondition(prior.full && a.revokeFullAccess()==nil)
            try await directBinding.checkLocation()
            let fresh=try directBinding.snapshot()
            precondition(!fresh.full && fresh.offer != prior.offer)
            try await Task.sleep(for:.milliseconds(450))
            precondition(p.process===connected && connected.isRunning)
            try await verifySlots(p,a,connected,wait)
            let recipient=try Recipient(a.provider)
            precondition(runtime.space.agentHome?.location==nil)
            try runtime.space.setAgentAccess(recipient,enabled:true,direct:true)
            try await directBinding.checkLocation()
            let granted=try directBinding.snapshot()
            precondition(a.agentGrant != nil && granted.offer != fresh.offer)
            try runtime.space.setAgentAccess(recipient,enabled:false,direct:true)
            let expired=try directBinding.send(PanelSend(event:UUID(),offer:granted.offer,text:"never replay"))
            precondition(!expired.accepted && a.engine==nil && a.agentGrant==nil)
            try await directBinding.checkLocation()
            precondition(p.process===connected && connected.isRunning && a.direct.text=="PRIVATE")
            let other=a.storage.appendingPathComponent("other-home")
            _=try Core.call(["desktop",other.path],["op":"agent","action":"create"])
            try runtime.space.connectAgent(AgentLocation(other),head:0)
            try await wait{p.process==nil && !connected.isRunning}
            precondition(!directBinding.valid)
            p.scenario="";try p.openDirect(a)
            a.provider=Provider()
            try await wait{p.process==nil}
            print("direct: cold start, unshared draft, stale offer, replay, stream, layout, project switch, reconnect and account invalidation passed")
            return
        }
        if scenario=="quiet" {
            precondition(!runtime.projectsLoaded && !link.connected && runtime.space.loop != nil)
            precondition(!visible("智能体 · 任务") && host.statusMenuForProbe != nil)
            _=host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false)
            precondition(visible("智能体 · 任务"));checkControls();print("quiet and Dock passed");return
        }
        if scenario=="paused" {
            precondition(!runtime.projectsLoaded && !link.connected && runtime.mode == .paused)
            checkControls();print("pause wins");return
        }
        if scenario=="safe" {
            precondition(!runtime.projectsLoaded && !link.connected && visible("OrdinX · 安全启动"))
            checkControls();print("safe launch wins");return
        }
        await host.projectLoad?.value
        precondition(runtime.projectsLoaded && !visible("OrdinX"))
        if scenario=="file-stop" || scenario=="file-restart" {
            let child=link.child!
            try await wait{!link.connected}
            precondition(child.terminationStatus==(scenario=="file-stop" ? 102:103))
            precondition(runtime.active.base==0 && runtime.active.goal.isEmpty && runtime.active.text=="我改了 📝")
            if scenario=="file-stop" {_exit(0)} // no applicationWillTerminate, after checkpoint acknowledgement
            print("restored file checkpoint from previous host process without a project commit");return
        }
        if scenario=="handoff" {
            guard let writing=link.child else{throw Problem("no writing child")}
            precondition(link.surface == .writing && !visible("智能体 · 任务"))
            try await wait{!link.connected}
            guard let run=d.engine?.runID else{throw Problem("no running handoff: \(d.textRestriction ?? d.error ?? d.phase)")}
            precondition(writing.terminationStatus==0 && link.lastFrame?.run==run && !visible("智能体 · 任务"))
            try await wait{!d.locked}
            precondition(d.runReceipt?["run_id"] as? String==run.uuidString && !visible("智能体 · 任务"))
            link.scenario="handoff-read";host.openClassicChat()
            let reader=link.child!
            try await wait{!link.connected}
            precondition(reader.terminationStatus==87 && link.surface == .classicChat && d.versions.first?.id==1)
            print("cold writing → normal close during stream → no windows → independent Classic received same result");return
        }
        if scenario=="panels" {
            try await wait{link.lastFrame != nil}
            let panel=runtime.panel,classic=link.child!,scope=try ProjectScope(runtime.space,d.root!,d.provider)
            precondition(link.surface == .classicChat && link.lastFrame?.title=="handoff" && !visible("OrdinX"))
            let spec:Object=["title":"光点","body":[["type":"dot","id":"light"],["type":"slider","id":"light"],["type":"button","id":"light","set":"60","text":"重置"]]]
            func call(_ args:Object)throws->Object {try panel.handle(args,desk:d,project:scope)}
            func read()->Object {(try? call(["op":"panel_read"])) ?? [:]}
            panel.scenario="exercise"
            let first=try call(["op":"panel_show","input":spec]),renderer=panel.process!
            precondition(renderer.processIdentifier != classic.processIdentifier && renderer.processIdentifier != getpid())
            try await wait{read()["rendered"] as? Bool==true && (read()["values"] as? [String:String])?["light"]=="43"}
            let change:Object=["values":["light":"60"]]
            precondition((try? call(["op":"panel_show","id":first["id"]!,"input":change]))==nil)
            let id=read()["id"]!
            precondition((try? call(["op":"panel_show","id":id,"input":["title":"bad","body":[["type":"slider","id":"x"],["type":"toggle","id":"x"]]]]))==nil)
            _=try call(["op":"panel_show","id":id,"input":change])
            try await wait{read()["rendered"] as? Bool==true}
            precondition((read()["values"] as? [String:String])?["light"]=="60")
            _=host.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false)
            try await wait{!link.connected};precondition(classic.terminationStatus==104)
            precondition(renderer.isRunning);checkControls();host.openClassicChat()
            try await wait{link.lastFrame?.title=="handoff"}
            _=try call(["op":"panel_show","id":read()["id"]!,"input":["values":["light":"0"]]])
            try await wait{panel.process==nil && !renderer.isRunning};precondition(renderer.terminationStatus==105)
            precondition(link.connected);checkControls()
            _=try call(["op":"panel_delete","id":read()["id"]!])
            host.disconnectProject();link.scenario="classic-full";host.openClassicChat()
            try await wait{d.engine != nil || d.messages.last?.body=="panel-ok"}
            try await wait{!d.locked}
            precondition(d.messages.last?.body=="panel-ok" && panel.process==nil && link.connected)
            print("loopback model → display → native window → event → read → replace → close passed")
            precondition(d.fullAccessID != nil)
            _=try call(["op":"panel_delete","id":read()["id"]!])
            panel.scenario="send-project";_=try call(["op":"panel_show","input":spec])
            let sending=panel.process!
            try await wait{!sending.isRunning && panel.process==nil}
            precondition(sending.terminationStatus==109 && d.messages.filter{$0.body=="panel-project"}.count==1)
            try await wait{!d.locked}
            precondition(d.messages.last?.body=="第一段完成" && runtime.directDesk.dialogue.isEmpty)
            let binding=try PanelSession(d,project:scope),before=try binding.snapshot()
            precondition(before.full && before.restriction==nil)
            precondition(d.revokeFullAccess()==nil)
            let denied=try binding.send(PanelSend(event:UUID(),offer:before.offer,text:"revoked"))
            precondition(!denied.accepted && d.engine==nil)
            try await binding.checkLocation()
            let after=try binding.snapshot()
            precondition(!after.full && after.offer != before.offer && after.restriction==nil)
            print("panel composer → full-access project once, stale send rejected, connection renewed in place")
            _=try call(["op":"panel_delete","id":read()["id"]!])
            panel.scenario="hang";_=try call(["op":"panel_show","input":spec])
            let blocked=panel.process!
            try await Task.sleep(for:.milliseconds(500));precondition(blocked.isRunning);checkControls()
            runtime.pause();try await wait{!blocked.isRunning};precondition(panel.process==nil && link.connected)
            print("default Classic and panel: separate PIDs, live update, stale/invalid rejection, independent exits, pause passed");return
        }
        if ["startup-exit","startup-hang","hang"].contains(scenario) {
            precondition(link.surface == .classicChat && !visible("智能体 · 任务"))
        }else{precondition(visible("智能体 · 任务"))}
        if scenario=="missing" {
            precondition(!link.connected);checkControls();print("missing client survived");return
        }
        let child=link.child!
        if scenario=="startup-hang" || scenario=="hang" {
            if scenario=="hang" {try await wait{link.lastFrame != nil}}
            let marker=link.blockReport!.fileHandleForReading
            let observed=await Task.detached{()->Bool in
                var record=Data()
                while record.count<32768 {
                    let data=marker.availableData
                    if data.isEmpty {break}
                    record.append(data)
                    if record.range(of:Data("BLOCKED\n".utf8)) != nil{return true}
                }
                return false
            }.value
            precondition(observed)
            precondition(child.isRunning && link.connected)
            checkControls()
            host.disconnectProject()
            try await wait{!child.isRunning}
            precondition(child.terminationStatus==0)
            print(scenario,"controls and EOF passed");return
        }
        if scenario=="startup-exit" || scenario=="oversize" {
            try await wait{!link.connected}
            if scenario=="startup-exit" {precondition(child.terminationStatus==77)}
            checkControls();print(scenario,"disconnected");return
        }
        if scenario=="draft-crash" {
            try await wait{!link.connected}
            precondition(child.terminationStatus==84 && !d.locked && d.goal=="留到明天 📝")
            precondition(d.needsProjectConfirmation(d.projectTarget))
            print("draft acknowledged before abrupt client exit");return
        }
        if scenario=="draft-restart" {
            try await wait{!link.connected}
            precondition(child.terminationStatus==85 && !runtime.inProgress)
            let restored=runtime.active
            precondition(restored.goal=="留到明天 📝" && restored.needsProjectConfirmation(restored.projectTarget))
            try await verifyEditor(runtime)
            print("restored unsent draft after host restart and recent roundtrip; conflict, replay and write failure checks passed");return
        }
        if scenario=="navigate" {
            try await wait{!link.connected}
            precondition(child.terminationStatus==86 && !runtime.inProgress && runtime.active.goal=="空白对话草稿")
            precondition(d.messages.filter{$0.body=="background"}.count==1 && d.versions.first?.id==4)
            let run=d.runReceipt?["run_id"] as? String
            precondition(run != nil && runtime.active.root==nil)
            print("background run completed, rejoined original result and recovered separate blank draft");return
        }
        if scenario=="reopen" {
            precondition(d.computerEnabled && d.fullAccessID==runtime.directDesk.fullAccessID)
            runtime.directDesk.revokeFullAccess()
            precondition(!d.computerEnabled)
            precondition(d.messages.contains{$0.body=="第一段完成"} && d.engine==nil && d.agentGrant != nil)
            try await wait{link.lastFrame?.rows.last?.body=="第一段完成"}
            print("reopen restored project result and grant");return
        }
        if scenario=="permission" {
            _=try runtime.space.shelf.save(Kept(kind:.text,title:"PRIVATE-CHOICE",body:"PRIVATE-BODY",origin:"owner"))
            try await wait{!link.connected}
            precondition(child.terminationStatus==83 && d.scopePrompt != nil)
            let blocked=try ProjectChannel(runtime)
            let frame=try await blocked.respond(ProjectPoll())
            let denied=try await blocked.respond(ProjectPoll(command:.init(offer:frame.offer,operation:.open(frame.choices.first!.id))))
            precondition(denied.ack == .rejected && runtime.active===d && d.scopePrompt != nil)
            let prompt=d.scopePrompt!
            precondition(prompt.run==d.engine?.runID && prompt.choices.count==1)
            host.tasks();checkControls()
            let card=NSHostingView(rootView:ScopeCard(desk:d,prompt:prompt));card.layoutSubtreeIfNeeded()
            d.resolveScope(prompt) // explicit refusal via the same native callback
            try await wait{!d.locked}
            precondition(d.messages.last?.body=="拒绝已收到" && runtime.space.projectGrants.isEmpty)
            print("permission survived client exit; owner refusal returned, no grant");return
        }
        if scenario=="supplement" {
            precondition(!d.computerEnabled)
            try await wait{link.lastFrame?.live=="第一段" || !link.connected}
            guard let run=d.engine?.runID,link.lastFrame?.run==run else{throw Problem("writing client failed before streaming")}
            d.editProjectText("one supplement");d.send(at:d.projectTarget)
            precondition(d.engine?.runID==run && d.error==nil)
            try await wait{!link.connected}
            precondition(d.runReceipt?["run_id"] as? String==run.uuidString)
            precondition(d.messages.filter{$0.body.contains("门外没有人。")}.count==1)
            precondition(child.terminationStatus==82 && !d.locked && d.goal.isEmpty && d.waiting.isEmpty)
            precondition(d.messages.filter{$0.body=="one supplement"}.count==1 && d.versions.first?.id==2)
            let edit=try ProjectChannel(runtime)
            let prior=try await edit.respond(ProjectPoll())
            let original=d.root!,moved=original.deletingLastPathComponent().appendingPathComponent("moved")
            let fm=FileManager.default
            try fm.moveItem(at:original,to:moved);try fm.copyItem(at:moved,to:original)
            do{_=try await edit.respond(ProjectPoll(command:.init(offer:prior.offer,operation:.save("must not replace"))));preconditionFailure()}catch{}
            try fm.removeItem(at:original);try fm.moveItem(at:moved,to:original)
            print("writing selection, live reply, Classic supplement delivered in same turn, replaced project refused");return
        }
        host.disconnectProject()
        let provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[2],model:"fixture",streaming:true,anonymous:true)
        try runtime.space.keep(provider,nickname:"local")
        d.provider=provider
        let recipient=try Recipient(provider)
        try runtime.space.setAgentAccess(recipient,enabled:true)
        _=try runtime.space.agentControl("save",["name":"START.md","base":0,"text":"project-home"])
        runtime.directDesk.editDirect("PRIVATE-DIRECT")
        host.projectModel();precondition(visible("项目模型设置"))
        let channel=try ProjectChannel(runtime)
        func reject(_ change:()throws->Void)async throws {
            let frame=try await channel.respond(ProjectPoll())
            try change()
            let answer=try await channel.respond(ProjectPoll(command:.init(offer:frame.offer,operation:.save("must not replace"))))
            precondition(answer.ack == .rejected && !d.locked)
        }
        try await reject{d.provider.account=UUID()};d.provider=provider
        try await reject{d.base+=1};d.base=0
        try await reject{d.selected+=1};d.selected=0
        try await reject{d.goal="PRIVATE-DRAFT"}
        precondition(d.goal=="PRIVATE-DRAFT");d.goal=""
        try await reject{try runtime.space.setAgentAccess(recipient,enabled:false);try runtime.space.setAgentAccess(recipient,enabled:true)}
        var grant=Access(recipient:recipient);grant.works=true
        try runtime.space.authorize(grant)
        try await reject{try runtime.space.authorize(grant)}
        try await reject{try d.allowFullAccess(for:recipient)};d.revokeFullAccess()
        try await reject{d.online.writes=true};d.online.writes=false
        try await reject{runtime.pause()};try runtime.resume()
        try await reject{d.stagedImage=Data([1])};d.stagedImage=nil
        print("stale identity, version, scope, paused, image and draft rejected")
        try d.allowFullAccess(for:recipient)
        let full=d.fullAccessID
        runtime.pause();try runtime.resume()
        precondition(full != nil && d.fullAccessID==full)
        let beforeSave=try await channel.respond(ProjectPoll())
        ProjectIO.writes.isSuspended=true
        let save=Task {try await channel.respond(ProjectPoll(command:.init(offer:beforeSave.offer,operation:.save("discard"))))}
        try await wait{ProjectIO.writes.operationCount>0}
        runtime.directDesk.revokeFullAccess()
        ProjectIO.writes.isSuspended=false
        let refused=try await save.value
        precondition(refused.ack == .rejected && d.goal.isEmpty)
        try d.allowFullAccess(for:recipient)
        let current=d.fullAccessID
        precondition(current != nil && current != full)
        let stale=try await channel.respond(ProjectPoll())
        precondition(stale.restriction==nil && stale.destination.contains("完全权限"))
        link.scenario="submit";host.openProjectWindow()
        guard let sender=link.child else{throw Problem("missing sender")}
        try await wait{!link.connected}
        precondition(sender.terminationStatus==78)
        let run=d.engine!.runID
        ProjectIO.browsing.isSuspended=true
        defer{ProjectIO.browsing.isSuspended=false}
        d.browse(d.base)
        try await wait{ProjectIO.browsing.operationCount>0}
        checkControls()
        precondition(d.engine?.runID==run && d.browsing != nil)
        precondition(link.lastFrame?.ack == .accepted && link.lastFrame?.run==run)
        let old=d.projectTarget
        let second=try ProjectChannel(runtime)
        let during=try await second.respond(ProjectPoll())
        let replay=try await second.respond(ProjectPoll(command:.init(offer:stale.offer,operation:.send)))
        precondition(replay.ack == .rejected && d.waiting.isEmpty)
        link.scenario="observe";host.openProjectWindow()
        let observer=link.child!
        try await wait{!link.connected}
        precondition(observer.terminationStatus==79 && link.lastFrame?.run==run && link.lastFrame?.live=="第一段")
        link.scenario="complete";host.openProjectWindow()
        let final=link.child!
        try await wait{!link.connected}
        precondition(d.browsing==nil)
        ProjectIO.browsing.isSuspended=false
        precondition(final.terminationStatus==80 && !d.locked && d.versions.first?.id==1)
        precondition(d.runReceipt?["run_id"] as? String==run.uuidString)
        do{try d.submitProject("late",at:old);preconditionFailure()}catch{}
        let late=try await second.respond(ProjectPoll(command:.init(offer:replay.offer,operation:.send)))
        precondition(late.ack == .rejected && !d.locked && during.run==run)
        precondition(runtime.directDesk.direct.text=="PRIVATE-DIRECT")
        d.editProjectText("check before send")
        let initial=d.projectTarget
        precondition(!d.needsProjectConfirmation(initial))
        d.provider.account=UUID()
        precondition(d.needsProjectConfirmation(d.projectTarget))
        d.send(at:initial)
        precondition(d.engine==nil && d.goal=="check before send" && d.error != nil)
        d.error=nil;d.editProjectText("");d.provider=provider
        let edit=d.editTarget
        d.text="newer buffer"
        d.saveFile(at:edit)
        precondition(!d.busy && d.error != nil && d.text=="newer buffer")
        d.error=nil;d.text=d.original
        let switched=try ProjectChannel(runtime)
        let prior=try await switched.respond(ProjectPoll())
        try await runtime.change()
        do{_=try await switched.respond(ProjectPoll(command:.init(offer:prior.offer,operation:.save("must not replace"))));preconditionFailure()}catch{}
        precondition(runtime.active.fullAccessID==current)
        try await runtime.change(to:d.root)
        precondition(runtime.active.fullAccessID==current)
        precondition(host.applicationShouldTerminate(NSApp) == .terminateNow)
        print("one project turn survived sender exit, live text, second exit, receipt, stale supplement and project switch")
    }
}

@MainActor private func verifyEditor(_ runtime:AgentRuntime)async throws {
    let d=runtime.active,channel=try ProjectChannel(runtime)
    let start=try await channel.respond(ProjectPoll())
    func apply(_ command:ProjectCommand)async throws->ProjectFrame {
        try await channel.respond(ProjectPoll(command:command))
    }
    var editor=ProjectEditor()
    editor.load(start)
    editor.edit("a",at:start)
    let first=editor.request(start)!
    editor.edit("ab",at:start)
    let saved=try await apply(first)
    editor.receive(saved,after:first)
    precondition(editor.dirty && editor.text=="ab" && d.goal=="a" && editor.needsConfirmation)
    let replay=try await apply(first)
    precondition(replay.ack == .rejected && d.goal=="a")
    editor.receive(replay,after:nil)
    let second=editor.request(replay)!
    d.editProjectText("PRIVATE-CLASSIC")
    let conflict=try await apply(second)
    editor.receive(conflict,after:second)
    precondition(editor.text=="ab" && editor.conflict && !editor.canSend && !editor.canLeave)
    precondition(conflict.ack == .rejected && conflict.input==nil && d.goal=="PRIVATE-CLASSIC")
    let leaked=String(decoding:try JSONEncoder().encode(conflict),as:UTF8.self)
    precondition(!leaked.contains("PRIVATE") && !leaked.contains(d.root!.lastPathComponent+"/versions"))
    d.editProjectText("")
    let current=try await channel.respond(ProjectPoll())
    editor.load(current);editor.edit("pending",at:current);editor.send(current)
    let save=editor.request(current)!
    let fm=FileManager.default,index=d.storage.appendingPathComponent("library.json"),backup=d.storage.appendingPathComponent("backup")
    try fm.moveItem(at:index,to:backup);try fm.createDirectory(at:index,withIntermediateDirectories:false)
    try Data([1]).write(to:index.appendingPathComponent("occupied"))
    let failed=try await apply(save)
    try fm.removeItem(at:index);try fm.moveItem(at:backup,to:index)
    editor.receive(failed,after:save)
    precondition(editor.saveFailed && !editor.busy && editor.text=="pending" && d.goal.isEmpty && !d.locked)
    editor.retry()
    let retry=editor.request(failed)!
    let retried=try await apply(retry)
    editor.receive(retried,after:retry)
    precondition(editor.needsConfirmation && editor.canLeave && d.goal=="pending")
    let bad=try await apply(.init(offer:retried.offer,operation:.open(UUID())))
    precondition(bad.ack == .rejected && runtime.active===d)
    let large=try await apply(.init(offer:bad.offer,operation:.save(String(repeating:"x",count:ProjectFrame.maxText+1))))
    precondition(large.ack == .rejected && d.goal=="pending")
    let cleared=try await apply(.init(offer:large.offer,operation:.save("")))
    let blank=try await apply(.init(offer:cleared.offer,operation:.open(cleared.choices.first!.id)))
    precondition(blank.ack == .accepted && blank.page != cleared.page && blank.rows.isEmpty)
    let late=try await apply(.init(offer:cleared.offer,operation:.save("late")))
    precondition(late.ack == .rejected && runtime.active.goal.isEmpty)
    let root=d.root!,moved=root.deletingLastPathComponent().appendingPathComponent("swap")
    try fm.moveItem(at:root,to:moved);try fm.copyItem(at:moved,to:root)
    let replaced=try await apply(.init(offer:late.offer,operation:.open(late.choices.first!.id)))
    precondition(replaced.ack == .rejected && runtime.active.root==nil && replaced.page==blank.page)
    try fm.removeItem(at:root);try fm.moveItem(at:moved,to:root)
    let reopened=try await apply(.init(offer:replaced.offer,operation:.open(replaced.choices.first!.id)))
    precondition(reopened.ack == .accepted && runtime.active.loadedLocation==d.loadedLocation)
    let archived=runtime.active
    archived.editProjectText("offline")
    try fm.moveItem(at:root,to:moved)
    try archived.remember()
    let snapshot=try JSONDecoder().decode(Library.self,from:Data(contentsOf:index))
    precondition(snapshot.places.first?.location==d.loadedLocation && snapshot.places.first?.input=="offline")
    try await runtime.change()
    try fm.copyItem(at:moved,to:root)
    do {try await runtime.change(to:root);preconditionFailure()}catch{}
    precondition(runtime.active.root==nil && runtime.active.goal.isEmpty)
    try fm.removeItem(at:root);try fm.moveItem(at:moved,to:root)
    try await runtime.change(to:root)
    precondition(runtime.active.goal=="offline" && runtime.active.windowInput==nil)
    runtime.active.editProjectText("")
    try runtime.active.remember()
    // Older indexes have neither provenance nor a directory identity.
    var legacy=try JSONDecoder().decode(Library.self,from:Data(contentsOf:index))
    legacy.places[0].location=nil;legacy.places[0].inputFromWindow=nil
    try JSONEncoder().encode(legacy).write(to:index,options:.atomic)
}

@MainActor private func verifySlots(_ manager:PanelManager,_ desk:Desk,_ main:Process,
    _ wait:(_ check:()->Bool)async throws->Void)async throws {
    func run(_ op:String,_ id:Any?=nil,_ input:Object?=nil)throws->Object {
        var args:Object=["op":op,"slot":"在场"]
        args["id"]=id;args["input"]=input
        return try manager.handle(args,desk:desk)
    }
    func ready()->Bool {(try? run("panel_read")["rendered"] as? Bool)==true}
    let spec:Object=["title":"在场","body":[["type":"row","body":[["type":"dot","size":12,"color":"blue"],["type":"status"]]],["type":"slider","id":"a"],["type":"slider","id":"b"]],"values":["b":"20"]]
    let first=try run("panel_show",nil,spec),one=manager.process("在场")!
    try await wait{ready()}
    let list=try run("panel_windows")["items"] as! [Object]
    precondition(list.count==2 && main !== one)
    let original=manager.testFrame("在场")!
    let patch=try run("panel_show",first["id"],["values":["b":"95"]])
    try verifyEditMerge(original,manager.testFrame("在场")!)
    let hot=try run("panel_show",patch["id"],["title":"在场 · 热改","values":["a":"32"]])
    try await wait{ready()}
    precondition(manager.process("在场")===one)
    precondition((try? run("panel_delete",first["id"]))==nil)
    manager.scenario("在场","hang")
    let hanging=try run("panel_restart",hot["id"])
    let blocked=manager.process("在场")!
    try await Task.sleep(for:.milliseconds(600))
    precondition(blocked.isRunning && !ready() && main.isRunning)
    manager.scenario("在场","")
    let fresh=try run("panel_restart",hanging["id"])
    let two=manager.process("在场")!
    try await wait{ready() && !one.isRunning && !blocked.isRunning}
    precondition(two !== one && (fresh["values"] as? [String:String])?["a"]=="32")
    let parked=try run("panel_close",fresh["id"])
    try await wait{!two.isRunning}
    let resumed=try run("panel_focus",parked["id"])
    try await wait{ready()}
    let three=manager.process("在场")!
    _=try run("panel_focus",resumed["id"])
    precondition(manager.process("在场")===three)
    _=try run("panel_delete",resumed["id"])
    var custom=spec
    custom["drawing"]="function handle(){return []}"
    let new=try run("panel_show",nil,custom)
    try await wait{!three.isRunning && ready()}
    precondition((try? run("panel_close",resumed["id"]))==nil)
    let initial=manager.testFrame("在场")!,live=manager.process("在场")!
    let edited=try run("panel_show",new["id"],["title":"改标题"])
    precondition(manager.testFrame("在场")?.drawingID==initial.drawingID)
    custom["drawing"]="function handle(){return [{x:1,y:2}]}"
    let replaced=try run("panel_show",edited["id"],custom)
    try await wait{ready()}
    let updated=manager.testFrame("在场")!
    precondition(updated.drawingID != initial.drawingID && updated.layout==initial.layout && manager.process("在场")===live)
    let restored=try run("panel_restore",replaced["id"],custom)
    precondition(manager.testFrame("在场")?.drawingID != updated.drawingID)
    custom["drawing"]=String(repeating:"x",count:12289)
    precondition((try? run("panel_show",restored["id"],custom))==nil)
    _=try run("panel_delete",restored["id"])
    try await wait{!live.isRunning}
    let after=try run("panel_windows")["items"] as! [Object]
    precondition(after.count==1 && manager.process===main && main.isRunning && desk.direct.text=="PRIVATE")
    print("two slots: hot patch, stale rejection, restart, park, resume, deletion passed")
}

private func verifyEditMerge(_ original:PanelFrame,_ patch:PanelFrame)throws {
    precondition(original.layout==patch.layout && original.revision != patch.revision)
    for inFlight in [false,true] {
        for mode in ["unchanged","different","same","restore"] {
            var edits=PanelEdits(),initial=original
            _=edits.merge(&initial,previous:nil)
            edits.pending["a"]="43"
            let poll=PanelPoll(layout:original.layout,seen:original.revision,id:inFlight ? "a":nil,
                               value:edits.take(inFlight ? "a":nil),base:"80")
            var update=mode=="unchanged" ? original:patch
            if mode=="same" {update.values["a"]="55"}
            if mode=="restore" {update.layout=UUID()}
            try update.apply(poll)
            let notice=edits.merge(&update,previous:original.layout)
            precondition((notice != nil)==(mode=="same" || mode=="restore"))
            precondition(update.values["a"]==(mode=="restore" ? "80":"43"))
            precondition(update.values["b"]==(mode=="unchanged" ? "20":"95"))
            precondition(edits.pending.isEmpty==(inFlight || mode=="restore"))
        }
    }
    print("queued/in-flight controls: baseline, disjoint, conflict, reset passed")
}

// Continue the model-created main slot through a real renderer replacement.
// Only ordinary acknowledged control changes signal progress across the pipe.
@MainActor private func verifyReturnPath(_ p:PanelManager,_ a:Desk,
    _ wait:(_ check:()->Bool)async throws->Void)async throws {
    func read()throws->Object {try p.handle(["op":"panel_read"],desk:a)}
    func ready(_ value:String)->Bool {
        guard let row=try? read(),row["rendered"] as? Bool==true else{return false}
        return (row["values"] as? [String:String])?["light"]==value
    }
    guard let old=p.process,ready("32") else{throw Problem("missing hot edit")}
    let id=try read()["id"]!
    a.editDirect("PRIVATE-escape")
    try a.allowFullAccess(for:Recipient(a.provider))
    p.scenario="return-path"
    _=try p.handle(["op":"panel_restart","id":id],desk:a)
    let next=p.process!
    try await wait{!old.isRunning && ready("33")}
    precondition(old !== next && a.computerEnabled)
    precondition(a.revokeFullAccess()==nil)
    try await wait{ready("34") && a.engine==nil}
    precondition(p.process===next && next.isRunning && !a.computerEnabled)
    precondition(a.dialogue.last?.text=="continued" && a.direct.text=="PRIVATE-escape")
    _=try p.handle(["op":"panel_delete","id":read()["id"]!],desk:a)
    try await wait{!next.isRunning}
    let windows=try p.handle(["op":"panel_windows"],desk:a)["items"] as! [Object]
    precondition(windows.isEmpty && p.process==nil && a.root==nil)
    print("model-grown main → restart → revoke with draft → confirmed send and reply → delete passed")
}
