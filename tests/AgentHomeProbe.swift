import SwiftUI

@main struct AgentHomeProbe {
    @MainActor static func main()async throws {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let fm=FileManager.default
        let a=Desk.hostStorage,b=a.deletingLastPathComponent().appendingPathComponent("B")
        let old=a.appendingPathComponent("AgentSpace"),other=b.appendingPathComponent("AgentSpace")
        let p=Provider(address:"http://127.0.0.1:1",model:"test",anonymous:true)
        let recipient=try Recipient(p)
        let legacy=Autonomy(charter:"owner-A",grants:[.init(recipient:recipient)])
        let grant=legacy.grants[0].id
        func seed(_ folder:URL,_ root:URL,_ text:String)throws {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            let profile=ModelProfile(recipient:recipient,nickname:"same",streaming:false,anonymous:true)
            var copy=legacy
            copy.charter="owner-"+text
            let state=SpaceState(autonomy:copy,profiles:[profile])
            try JSONEncoder().encode(state).write(to:folder.appendingPathComponent("Personal.json"))
            let lib=Library(places:[],address:"",model:"",streaming:false,selectedAccount:p.account)
            try JSONEncoder().encode(lib).write(to:folder.appendingPathComponent("library.json"))
            _=try Core.call(["desktop",root.path],["op":"agent","action":"create"])
            _=try Core.call(["desktop",root.path],["op":"agent","action":"save","base":0,"name":"START.md","text":text])
        }
        func note(_ s:Space)throws ->String {try s.agentControl("read",["name":"START.md"])["text"] as? String ?? ""}
        func check(_ test:@autoclosure ()throws ->Bool,_ line:Int=#line)throws {
            guard try test() else {throw Problem("failed check line \(line)")}
        }
        try seed(a,old,"A")
        try seed(b,other,"B")
        if CommandLine.arguments.contains("missing") {
            let saved=a.appendingPathComponent("saved")
            try fm.moveItem(at:old,to:saved)
            let r=Rooms(Desk())
            r.startAgent(.safe)
            try check(r.space.agentProblem != nil && r.space.grantForSpace(p)==nil)
            try check((try? r.space.setAgentAccess(recipient,enabled:true))==nil)
            try check(!fm.fileExists(atPath:old.path) && !fm.fileExists(atPath:AgentHome.freshRoot.path))
            try r.space.connectAgent(AgentLocation(saved),head:1)
            try check(note(r.space)=="A" && r.space.grantForSpace(p)==nil)
            try check(r.space.autonomy.charter=="owner-A")
            print("PASS absent legacy directory, explicit reconnect, no grant replay")
            return
        }
        let d=Desk(),r=Rooms(d)
        d.provider=p;r.directDesk.provider=p
        try check(d.agentGrant==grant && r.directDesk.agentGrant==nil)
        try r.space.setAgentAccess(recipient,enabled:true,direct:true)
        try check(r.directDesk.agentGrant != nil && r.directDesk.agentGrant != grant && d.agentGrant==grant)
        try check(note(r.space)=="A" && r.space.state.autonomy==nil)
        let request=try r.directDesk.agentRequest()
        try check(request?["charter"] as? String=="owner-A")
        try check(!d.computerEnabled)
        try d.allowFullAccess(for:recipient)
        let full=d.fullAccessID
        try check(full != nil && r.directDesk.fullAccessID==full)
        let identity=try AgentLocation(old).identity
        try check(request?["identity"] as? String==identity)
        try r.openSpace(b){review in
            precondition(review.alternativeHead==1 && review.canKeep)
            return .cancel
        }
        try check(r.active===d && d.agentGrant==grant)
        try r.openSpace(b){_ in .keep}
        try check(r.active.fullAccessID==full && r.directDesk.fullAccessID==full)
        try check(note(r.space)=="A" && r.space.autonomy.charter=="owner-A")
        try check(r.space.grantForSpace(p)==nil && r.active.agentGrant==nil)
        try r.space.setAgentAccess(recipient,enabled:true)
        try check(r.space.grantForSpace(p) != grant && r.space.grantForSpace(p) != nil)
        try r.space.saveCharter("updated")
        try r.openSpace(a){_ in .keep}
        try check(r.space.grantForSpace(p)==grant && r.space.autonomy.charter=="updated")
        try r.openSpace(b){_ in .useIncoming}
        try check(!r.active.computerEnabled && !r.directDesk.computerEnabled)
        try check(note(r.space)=="B" && r.space.grantForSpace(p)==nil)
        try check(Space(a).grantForSpace(p)==nil)
        try r.space.setAgentAccess(recipient,enabled:true)
        let bGrant=r.space.grantForSpace(p)
        let moved=b.appendingPathComponent("moved")
        try fm.moveItem(at:other,to:moved)
        try check(r.space.agentProblem != nil && r.space.grantForSpace(p)==nil)
        try check((try? note(r.space))==nil && !fm.fileExists(atPath:other.path))
        try fm.copyItem(at:old,to:other)
        try check((try? note(r.space))==nil)
        try r.space.connectAgent(AgentLocation(moved),head:1)
        try check(note(r.space)=="B" && r.space.grantForSpace(p)==bGrant)
        try r.space.connectAgent(AgentLocation(old),head:1)
        try check(note(r.space)=="A" && r.space.grantForSpace(p)==nil)
        r.stopBackground()
        let later=Rooms(Desk())
        later.startAgent(.safe)
        try check(note(later.space)=="A" && later.space.autonomy.charter=="updated")
        try await later.activateProjects(openLast:false)
        try check(note(later.space)=="A" && later.space.grantForSpace(p)==nil)
        later.active.provider=p
        try later.active.allowFullAccess(for:recipient)
        let good=try Data(contentsOf:AgentHome.record)
        let broken=Data("bad".utf8)
        try broken.write(to:AgentHome.record,options:.atomic)
        try check(later.directDesk.revokeFullAccess() != nil && !later.active.computerEnabled)
        try good.write(to:AgentHome.record,options:.atomic)
        later.space.loadAgentHome()
        try check(!later.active.computerEnabled && later.active.revokeFullAccess()==nil)
        try check(AgentHome.read().fullAccess==nil)
        try broken.write(to:AgentHome.record,options:.atomic)
        let rescue=Rooms(Desk());rescue.startAgent(.safe)
        try check(rescue.space.agentProblem != nil && rescue.space.grantForSpace(p)==nil)
        try check(Data(contentsOf:AgentHome.record)==broken)
        try rescue.space.recoverAgent(AgentLocation(old),head:1)
        let backups=try fm.contentsOfDirectory(at:AgentHome.directory,includingPropertiesForKeys:nil).filter{$0.pathExtension=="bak"}
        try check(backups.count==1 && Data(contentsOf:backups[0])==broken)
        try check(rescue.space.autonomy.charter.isEmpty && rescue.space.grantForSpace(p)==nil)
        try check(note(rescue.space)=="A" && rescue.classicDeferred)
        let reusable=Rooms(Desk())
        reusable.startAgent(.safe)
        try check(note(reusable.space)=="A" && reusable.space.grantForSpace(p)==nil)
        try await reusable.activateProjects(openLast:false)
        let target=a.deletingLastPathComponent().appendingPathComponent("restored")
        let archive=try reusable.space.archive(places:[])
        try Space.unpack(archive,to:target)
        try reusable.openSpace(target){_ in .keep}
        try check(note(reusable.space)=="A" && reusable.space.profiles.isEmpty)
        try reusable.openSpace(a){_ in .keep}
        try check(note(reusable.space)=="A" && reusable.space.grantForSpace(p)==nil)
        reusable.stopBackground()
        print("PASS legacy grants, cancel, stay, alternate, cloned profile, missing/replaced directory, reconnect, safe/Classic, damaged binding")
    }
}
