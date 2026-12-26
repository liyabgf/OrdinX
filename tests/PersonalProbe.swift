import SwiftUI
import WebKit
@main struct PersonalProbe{
    @MainActor static func main()async throws{
        let args=CommandLine.arguments,dir=URL(fileURLWithPath:CommandLine.arguments[1])
        let address="http://127.0.0.1:"+args[2]
        print("Personal: desk");fflush(stdout)
        let d=Desk(),rooms=Rooms(d)
        defer{withExtendedLifetime(rooms){};Programs.shared.stopAll()}
        let space=rooms.space
        let first=Provider(address:address,model:"first",key:"ONLY-TEST")
        let second=Provider(address:address,model:"second",key:"ONLY-TEST")
        func require(_ ok:Bool,_ msg:String)throws{if !ok{throw Problem(msg)}}
        @MainActor func wait(_ desk:Desk)async throws{
            while desk.locked || !space.working.isEmpty{try await Task.sleep(nanoseconds:20_000_000)}
            if let error=desk.error{throw Problem(error)}
        }
        if args[3]=="restart"{
            d.boot()
            try require(d.error==nil,"boot failed")
            try require(d.provider.needsKey && d.provider.token.isEmpty && space.grant(d.provider) != nil,"boot must not read credentials")
            try require(space.services.isEmpty,"credential loaded on boot")
            let account=space.profiles.first!
            try require(d.provider.account==account.id,"profile changed")
            let legacy=Provider(address:address,model:"legacy",key:"OLD-TEST")
            let legacyProfile=ModelProfile(recipient:try Recipient(legacy),nickname:"legacy",streaming:false,anonymous:false)
            try space.change{$0.profiles?.append(legacyProfile)}
            try d.selectModel(legacyProfile)
            try require(d.sheet=="model" && d.provider.needsKey,"old account should request re-entry")
            let legacyRead=try? space.provider(for:legacyProfile.recipient)
            try require(legacyRead==nil,"old model must not query keychain")
            var replacement=d.provider
            replacement.key="ONLY-TEST"
            try require(replacement.account != legacyProfile.id && !replacement.needsKey,"replacement must not inherit grants")
            try space.keep(replacement,nickname:"replacement")
            guard let newProfile=space.profiles.first(where:{$0.id==replacement.account}) else{throw Problem("replacement missing")}
            try space.forget(legacyProfile)
            try space.forget(newProfile)
            d.sheet=""
            try d.selectModel(account)
            let keyFile=ModelKeys.directory.appendingPathComponent(account.id.uuidString)
            let fm=FileManager.default
            let encrypted=try Data(contentsOf:keyFile)
            try require(encrypted.range(of:Data("ONLY-TEST".utf8))==nil,"plaintext key on disk")
            for (path,mode) in [(ModelKeys.directory,0o700),(keyFile,0o600),(ModelKeys.directory.appendingPathComponent("local.key"),0o600)] {
                let attrs=try fm.attributesOfItem(atPath:path.path)
                try require((attrs[.posixPermissions] as? NSNumber)?.intValue==mode,"unexpected permissions")
            }
            let locked=dir.appendingPathComponent("test-vault-"+account.id.uuidString+".locked")
            try Data().write(to:locked)
            try d.resolveAccount()
            try require(d.provider.token=="ONLY-TEST","model followed the locked keychain")
            let other=Provider(address:address,model:"other",key:"OTHER-TEST")
            try space.keep(other,nickname:"second")
            guard let alt=space.profiles.first(where:{$0.id==other.account}) else{throw Problem("missing second account")}
            space.services.removeAll()
            try d.selectModel(alt)
            try require(d.provider.token.isEmpty && d.provider.needsKey && space.services.isEmpty,"switch touched a key")
            try d.resolveAccount()
            try require(d.provider.token=="OTHER-TEST","wrong second key")
            try d.selectModel(account)
            try d.resolveAccount()
            try require(d.provider.token=="ONLY-TEST","wrong first key")
            let copy=ModelKeys(library:dir.appendingPathComponent("another-library"))
            let wrong=try? copy.read(account)
            try require(wrong==nil,"wrong library loaded a key")
            let archive=try JSONEncoder().encode(space.archive(places:[]))
            try require(archive.range(of:Data("ONLY-TEST".utf8))==nil && archive.range(of:encrypted)==nil,"credentials in export")
            try space.forget(alt)
            try require(!fm.fileExists(atPath:ModelKeys.directory.appendingPathComponent(alt.id.uuidString).path),"second key not removed")
            let held=dir.appendingPathComponent("missing-test")
            try fm.moveItem(at:keyFile,to:held)
            space.services.removeAll()
            d.provider=account.configuration
            d.goal="do not silently send"
            d.send()
            try require(d.sheet=="model" && d.engine==nil && d.goal=="do not silently send" && d.provider.token.isEmpty,"missing key did not preserve input")
            try fm.moveItem(at:held,to:keyFile)
            try d.resolveAccount()
            try require(d.provider.token=="ONLY-TEST","local reload failed")
            try fm.removeItem(at:locked)
            d.sheet="";d.goal=""
            let reopened=Desk()
            reopened.boot()
            try require(reopened.provider.needsKey && reopened.provider.token.isEmpty,"unexpected key on second boot")
            try reopened.resolveAccount()
            try require(reopened.provider.token=="ONLY-TEST","silent lookup failed")
            print("model key isolation, switch, missing key, restart passed")
            try require(space.routes.isEmpty,"deleted service returned")
            let synthetic=try space.provider(for:account.recipient)
            try require(synthetic.token=="ONLY-TEST","credential not restored")
            try space.forget(account)
            try require(space.grant(synthetic)==nil && space.profiles.isEmpty,"account not removed")
            let invalid=try? space.modelKeys.read(account)
            try require(invalid==nil && !fm.fileExists(atPath:keyFile.path),"removed key remained")
            try require(space.state.left.count==1 && space.state.right.count==1,"layout lost")
            space.start()
            try await Task.sleep(nanoseconds:100_000_000)
            try require(space.state.jobs.count==2 && space.state.jobs[0].paused && !space.state.jobs[0].inFlight,"interruption was replayed")
            space.loop?.cancel()
            let saved=try space.archive(places:d.recent)
            let bytes=try JSONEncoder().encode(saved)
            try require(!String(decoding:bytes,as:UTF8.self).contains("ONLY-TEST"),"secret in archive")
            let target=dir.appendingPathComponent("recovered")
            try Space.unpack(try JSONDecoder().decode(SpaceArchive.self,from:bytes),to:target)
            d.goal=""
            try rooms.openSpace(target)
            let fresh=rooms.space
            fresh.loop?.cancel()
            try require(fresh.state.grants.isEmpty && fresh.state.jobs.allSatisfy{$0.paused && !$0.inFlight},"unexpected authority")
            try require(fresh.state.left==space.state.left && fresh.state.right==space.state.right,"pins missing")
            let heads=try fresh.shelf.heads()
            try require(heads.count==5 && heads.allSatisfy{!Programs.shared.enabled($0,fresh.shelf)},"items or grants")
            let old=try fresh.shelf.all().first{$0.title=="面板" && $0.revision==2}!
            let state=try object(Data(contentsOf:Programs.shared.directory(old,fresh.shelf).appendingPathComponent("state.json")))
            try require(state["n"] as? Int==3,"lost service data")
            try require(rooms.active.recent.allSatisfy{$0.path.hasPrefix(target.path)},"stale paths")
            let relocated=try LiveFolder(dir.appendingPathComponent("source"))
            var permission=Access(recipient:try Recipient(second))
            permission.folders=[relocated]
            try fresh.authorize(permission)
            let paused=fresh.state.jobs[0]
            try fresh.bindModel(paused.id,to:second)
            try fresh.rebind(paused.id,provider:second,to:relocated.id)
            try require(fresh.state.jobs[0].paused && fresh.state.jobs[0].folder==relocated.id,"rebind unexpectedly executed")
            print("reopen, interrupted job, transfer without credentials, source rebind, imported history and program state passed")
            return
        }
        d.provider=first
        try require(!d.online.writes && !d.online.profile,"default web scope")
        let rule=try space.shelf.save(Kept(kind:.decision,title:"底线",body:"限定内部",origin:"本人"))
        let note=try space.shelf.save(Kept(kind:.text,title:"旧笔记",body:"PRIVATE-HIDDEN",origin:"本人"))
        let folder=try LiveFolder(dir.appendingPathComponent("source"))
        let file=URL(fileURLWithPath:folder.path).appendingPathComponent("result.txt")
        var a=Access(recipient:try Recipient(first))
        a.decisions=true;a.publish=true;a.folders=[folder]
        try space.authorize(a)
        let bound=space.grant(first)!
        print("Personal: build turn");fflush(stdout)
        d.goal="build";d.send();try await wait(d)
        try require(d.messages.contains{$0.who=="OrdinX" && $0.body=="built"} && d.candidate != nil,"build failed "+(d.messages.last?.body ?? ""))
        try d.remember()
        try require(d.messages.contains{$0.suggestion?.body=="检查今日更新"} && space.state.jobs.isEmpty,"unconfirmed assignment started")
        try require(d.messages.contains{$0.external?.url=="https://example.invalid/list"} && space.routes.isEmpty,"unconfirmed service")
        let initialActivity=try Activity.load(d.recent).0
        try require(initialActivity.first?.metrics?.contains("工具 6 次")==true,"missing audit")
        guard let app=try space.shelf.heads().first(where:{$0.kind == .page}) else{throw Problem("no program")}
        try require(space.state.left==[app.id] && app.program != nil,"no pinned program")
        let manager=Programs.shared
        print("Personal: program activation");fflush(stdout)
        try await manager.activate(app,space.shelf,sites:address)
        let value=try await manager.invoke(app,space.shelf,action:"increment",input:1)
        try require(value as? Int==1,"counter")
        let failed=try? await manager.invoke(app,space.shelf,action:"reject",input:1)
        try require(failed==nil && manager.status[app.address]?.contains("403")==true,"failed request")
        d.goal="update";d.send();try await wait(d)
        let revised=try space.shelf.heads().first{$0.id==app.id}!
        try require(revised.revision==2 && !manager.enabled(revised,space.shelf),"old grant survived")
        try await manager.activate(revised,space.shelf,sites:"")
        let n=try await manager.invoke(revised,space.shelf,action:"increment",input:1)
        try require(n as? Int==2,"lost state")
        print("published page, independent action, 403 and data reuse passed");fflush(stdout)
        let denied=try? space.perform(["op":"read","id":note.address],accessID:bound.id,recipient:bound.recipient,places:[])
        try require(denied==nil,"hidden note read")
        let link=try? folder.read("escape",listing:false,offset:0)
        try require(link==nil,"link read")
        let notAllowed=try? await space.invoke(["id":revised.address,"action":"increment","input":1],grant:bound)
        try require(notAllowed==nil,"read access also ran program")
        try space.authorize(Access(recipient:bound.recipient))
        let revoked=try? space.perform(["op":"read","id":rule.address],accessID:bound.id,recipient:bound.recipient,places:[])
        try require(revoked==nil,"revoked grant")
        try await d.blank(false)
        let next=rooms.active
        next.provider=second
        try space.keep(second,nickname:"test account")
        let route=try ServiceRoute(title:"报价",url:address+"/bound",method:"GET",header:"Bearer")
        try space.connect(route,key:"SERVICE-ONLY")
        var b=Access(recipient:try Recipient(second))
        b.routes=[route.id]
        b.items=[app.id];b.folders=[folder];b.publish=true;b.runnable=[revised.address]
        try space.authorize(b)
        next.goal="reuse";next.send();try await wait(next)
        try require(next.messages.last?.body=="reused","different model")
        try next.remember()
        let illegal=try? await route.fetch(["url":address+"/other"],store:space.secrets)
        try require(illegal==nil,"service destination override")
        let code="function handle(a,i,s){return http({service:'"+route.id.uuidString+"',input:{q:'workbench'}}).text}"
        let servicePage=try space.shelf.save(Kept(kind:.page,title:"外部查询",body:"<button>查</button>",origin:"test",program:code))
        try await manager.activate(servicePage,space.shelf,sites:"",routes:[route])
        let external=try await manager.invoke(servicePage,space.shelf,action:"get",input:1)
        try require(external as? String=="real-response","worker service failed")
        for path in ["echo","redirect","denied"]{
            let bad=try ServiceRoute(title:path,url:address+"/"+path,method:"POST",header:"X-API-Key")
            try space.connect(bad,key:"X-HIDDEN")
            let result=try? await bad.fetch(["input":["test":true]],store:space.secrets)
            try require(result==nil,"unsafe service reply")
            try space.disconnect(bad)
        }
        try space.disconnect(route)
        let after=try? await manager.invoke(servicePage,space.shelf,action:"get",input:1)
        try require(after==nil,"route not revoked")
        try manager.disable(servicePage,space.shelf)
        print("external API, endpoint substitution, rejection, echo, redirects and revocation passed")
        var changed=second;changed.key="OTHER"
        try require(space.grant(changed)==nil,"a different key inherited permissions")
        try space.addJob("watch",provider:second,minutes:1,count:5,calls:6,online:false,folderID:folder.id,path:"result.txt")
        let now=Date()
        space.poll(now:now.addingTimeInterval(70))
        try require(space.working.isEmpty && space.state.jobs.first?.remaining==5,"false wake")
        try Data("beta-updated".utf8).write(to:file,options:.atomic)
        space.poll(now:now.addingTimeInterval(145))
        space.poll(now:now.addingTimeInterval(148))
        try await wait(next)
        try require(space.state.jobs[0].remaining==4 && space.state.jobs[0].last=="watch complete","wrong wake "+space.state.jobs[0].last)
        try require(space.state.log.contains{$0.attention && $0.detail=="有新交付"},"missing notice")
        let reader=space.state.jobs[0].context!
        try await next.visit(reader)
        let live=rooms.active
        live.provider=first
        live.goal="未发的追问"
        try Data("gamma-new".utf8).write(to:file,options:.atomic)
        space.poll(now:now.addingTimeInterval(211))
        try await wait(live)
        try require(space.state.jobs[0].remaining==3 && !space.state.jobs[0].paused && live.goal=="未发的追问","reading paused assignment")
        try require(live.messages.contains{$0.body=="gamma complete"},"stale activity view")
        let stamp=space.state.jobs[0].stamp
        try Data("delta".utf8).write(to:file,options:.atomic)
        live.busy=true
        space.poll(now:now.addingTimeInterval(280))
        try require(space.state.jobs[0].stamp==stamp && !space.state.jobs[0].inFlight,"busy skipped an event")
        live.busy=false
        space.poll(now:now.addingTimeInterval(281))
        try await wait(live)
        try require(space.state.jobs[0].remaining==2 && space.state.jobs[0].last=="delta complete","queued change missing")
        let good=space.state.jobs[0].stamp
        try Data("retry-unchanged".utf8).write(to:file,options:.atomic)
        space.poll(now:now.addingTimeInterval(348))
        try await wait(live)
        try require(space.state.jobs[0].paused && space.state.jobs[0].stamp==good,"failed call consumed source")
        try space.resume(space.state.jobs[0].id,provider:second)
        space.poll(now:now.addingTimeInterval(420))
        try await wait(live)
        try require(space.state.jobs[0].remaining==0 && space.state.jobs[0].last=="retried" && space.state.jobs[0].stamp != good,"retry of same file lost")
        print("failed service did not consume unchanged update")
        live.goal=""
        try await live.visit(next.root!)
        let current=rooms.active
        current.provider=second
        try Data("beta-updated".utf8).write(to:file,options:.atomic)
        try space.addJob("timer",provider:second,minutes:10,count:1,calls:1,online:false,folderID:nil,path:"")
        space.poll(now:now.addingTimeInterval(660))
        try await wait(current)
        try require(space.state.jobs[1].remaining==0 && space.state.jobs[1].last.contains("次数已用完"),"limit ignored")
        let view=NSHostingView(rootView:PersonalSpacePanel().environmentObject(current))
        let win=NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:565),styleMask:[.borderless],backing:.buffered,defer:false)
        win.contentView=view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds:400_000_000)
        if let image=view.bitmapImageRepForCachingDisplay(in:view.bounds){
            view.cacheDisplay(in:view.bounds,to:image)
            try image.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:args[4]))
        }
        let origin=current.root!
        let file1=dir.appendingPathComponent("source/result.txt")
        current.goal=""
        current.add(file1);try await wait(current)
        let oldHead=current.base
        try Data("gamma".utf8).write(to:file1,options:.atomic)
        current.add(file1)
        try require(current.collision==file1,"same name was not detected")
        current.resolveCollision(file1,replace:true)
        try await wait(current)
        let old=try String(contentsOf:origin.appendingPathComponent("versions/"+String(oldHead)+"/files/result.txt"),encoding:.utf8)
        try require(current.text=="gamma" && old=="beta-updated","same name version data")
        try current.remember()
        try space.change{$0.jobs[0].inFlight=true;$0.jobs[0].remaining=1}
        print("second model, real source change, no duplicate, alert, budget, old grant refusal passed")
    }
}
