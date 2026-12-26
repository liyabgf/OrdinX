import Foundation
import AppKit

struct JobOffer:Codable,Identifiable{
    let id:UUID
    let source:Recipient
    let body:String
    let minutes:Int
    let count:Int
    let calls:Int
    let folder:UUID?
    let path:String
}
struct Mandate:Codable,Identifiable{
    var id=UUID()
    let instruction:String
    var recipient:Recipient
    var grant:UUID
    var folder:UUID?
    let path:String
    var stamp:String?
    var pendingStamp:String?=nil
    let period:Int
    var due:Date
    var remaining:Int
    let calls:Int
    let online:Bool
    var networkReviewed:Bool?
    var paused=false
    var inFlight=false
    var last="尚未运行"
    var context:URL?
    var stateLabel:String {
        if inFlight{return "正在处理"}
        if paused{return remaining==0 ? "中断，次数已用完":"已暂停"}
        if remaining==0{return "本次托付已结束"}
        return folder != nil ? "等待文件变化":"下次 "+due.formatted(date:.abbreviated,time:.shortened)
    }
}
@MainActor extension Space{
    func sourceStamp(_ grant:Access,_ folder:UUID,_ path:String)throws->String{
        guard let source=grant.folders.first(where:{$0.id==folder}),
              let stamp=try source.read(path,listing:false,offset:0)["version"] as? String else{throw Problem("无法核对监听文件")}
        return stamp
    }
    func addJob(_ goal:String,provider:Provider,minutes:Int,count:Int,calls:Int,online:Bool,folderID:UUID?,path:String,offer:JobOffer?=nil)throws{
        guard let access=grant(provider),!goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              minutes>=1 && minutes<=525600,count>=1 && count<=1000,calls>=1 && calls<=512 else{throw Problem("请先确认模型访问范围、托付内容和调用上限")}
        _=try provider.validate()
        if let offer {
            guard offer.source==access.recipient, state.confirmed?.contains(offer.id) != true else{throw Problem("模型已改变，或此建议已确认")}
        }
        let stamp=try folderID.map{try sourceStamp(access,$0,path)}
        services[provider.account]=provider
        let job=Mandate(instruction:goal,recipient:access.recipient,grant:access.id,folder:folderID,path:path,stamp:stamp,
                        period:minutes*60,due:Date().addingTimeInterval(Double(minutes*60)),remaining:count,calls:calls,online:online,networkReviewed:true)
        try change(SpaceLog(source:"我",action:"开始托付",detail:goal)){s in
            s.jobs.append(job)
            if let offer{s.confirmed=(s.confirmed ?? [])+[offer.id]}
        }
    }
    func updateJob(_ job:Mandate,_ event:SpaceLog?=nil)throws{
        guard state.jobs.contains(where:{$0.id==job.id}) else{return}
        try change(event){s in
            if let idx=s.jobs.firstIndex(where:{$0.id==job.id}){s.jobs[idx]=job}
        }
    }
    func pause(_ id:UUID,remove:Bool=false)throws{
        guard var job=state.jobs.first(where:{$0.id==id}) else{return}
        if remove{
            try change(SpaceLog(source:"我",action:"结束托付",detail:job.instruction)){$0.jobs.removeAll{$0.id==id}}
        }else{
            job.paused=true
            try updateJob(job)
        }
        working[id]?.stop()
    }
    func bindModel(_ id:UUID,to provider:Provider)throws{
        guard var job=state.jobs.first(where:{$0.id==id}),job.paused,!job.inFlight,
              let access=grant(provider) else{throw Problem("请先暂停，并确认新账户的访问范围")}
        _=try provider.validate()
        services[provider.account]=provider
        job.recipient=access.recipient
        job.grant=access.id
        // An account change must not carry the previous account's transcript.
        job.context=nil
        try updateJob(job,SpaceLog(source:"我",action:"重新绑定托付",detail:job.recipient.label))
    }
    func rebind(_ id:UUID,provider:Provider,to directory:UUID)throws{
        guard var job=state.jobs.first(where:{$0.id==id}),job.paused,!job.inFlight,job.folder != nil,
              let access=grant(provider),job.recipient==access.recipient else{throw Problem("请先暂停并切换到该托付的原模型")}
        _=try sourceStamp(access,directory,job.path)
        job.stamp=nil;job.pendingStamp=nil
        job.folder=directory
        try updateJob(job,SpaceLog(source:"我",action:"重选监听目录，等待手动恢复",detail:job.instruction))
    }
    func resume(_ id:UUID,provider:Provider)throws{
        guard var job=state.jobs.first(where:{$0.id==id}),!job.inFlight,job.remaining>0,
              let access=grant(provider),job.recipient==access.recipient else{throw Problem("请先恢复原模型与访问范围")}
        _=try provider.validate()
        job.grant=access.id
        if let folder=job.folder{_=try sourceStamp(access,folder,job.path)}
        services[provider.account]=provider
        job.networkReviewed=true
        job.paused=false
        job.due=Date()
        try updateJob(job)
    }
    func start(){
        guard loop==nil,rooms?.mode == .normal else{return}
        do{
            try restoreAgents()
            for var job in state.jobs where job.inFlight{
                job.inFlight=false
                job.paused=true
                job.last="上次异常退出，结果未确认，未重发"
                try updateJob(job,SpaceLog(source:"托付",action:job.last,detail:job.instruction,attention:true))
            }
            try change()
        }catch{issue=error.localizedDescription;return}
        loop=Task{[weak self] in
            while !Task.isCancelled{
                self?.poll()
                try? await Task.sleep(nanoseconds:5_000_000_000)
            }
        }
    }
    func poll(now:Date=Date()){
        guard let rooms,rooms.space===self,rooms.mode == .normal else{return}
        if loop != nil {for a in independents where a.phase == .ready {launchAgent(a)}}
        for var job in state.jobs where !job.paused && !job.inFlight && job.remaining>0 && job.due<=now {
            do{
                let service=try provider(for:job.recipient)
                guard let access=grant(service),access.id==job.grant,access.recipient==job.recipient else{
                    throw Problem("模型或授权改变，请重新确认")
                }
                _=try service.validate()
                if let url=job.context,rooms.all.contains(where:{$0.root?.resolvingSymlinksInPath()==url.resolvingSymlinksInPath() && $0.locked}){
                    continue
                }
                job.due=now.addingTimeInterval(Double(job.period))
                if let folder=job.folder {
                    let version=try sourceStamp(access,folder,job.path)
                    if version==job.stamp {try updateJob(job);continue}
                    job.pendingStamp=version
                }
                let desk=Desk()
                desk.alternateStorage=folder
                desk.background=true
                desk.rooms=rooms
                desk.provider=service
                desk.mandateAllowsWeb=job.online
                desk.callLimit=job.calls
                if let url=job.context {
                    try desk.load(url)
                }else{
                    try desk.startChat()
                    job.context=desk.root
                }
                guard desk.selected==desk.base else{throw Problem("未能载入当前稿") }
                guard desk.peers.isEmpty else{throw Problem("托付对话包含额外连接，请先核对")}
                job.inFlight=true;job.remaining-=1
                try updateJob(job,SpaceLog(source:"托付",action:"开始执行",detail:job.instruction))
                working[job.id]=desk
                desk.goal=job.instruction
                if let folder=job.folder {
                    desk.goal+="\n"+String(decoding:try encoded(["changed_source":folder.uuidString,"path":job.path,"version":job.pendingStamp ?? ""]),as:UTF8.self)
                }
                desk.send()
                if desk.engine==nil{
                    job.remaining+=1
                    throw Problem(desk.error ?? "执行未启动")
                }
                desk.onBackgroundSettled={ [weak self,id=job.id] desk in
                    guard self?.working[id]===desk else{return}
                    self?.complete(id,desk)
                }
            }catch{
                working[job.id]=nil
                job.paused=true;job.inFlight=false;job.last=error.localizedDescription
                do{try updateJob(job,SpaceLog(source:"托付",action:"需要处理",detail:job.last,attention:true))}
                catch{issue=error.localizedDescription}
            }
        }
    }
    private func complete(_ id:UUID,_ desk:Desk){
        working[id]=nil
        guard var job=state.jobs.first(where:{$0.id==id}) else{return}
        job.inFlight=false
        let receipt=desk.runReceipt
        let failed=desk.error != nil || !["conversation","review"].contains(receipt?["state"] as? String ?? "")
        if failed {job.paused=true}
        else if let observed=job.pendingStamp {job.stamp=observed}
        job.pendingStamp=nil
        if let url=job.context{
            for reader in rooms?.all ?? [] where reader.root?.resolvingSymlinksInPath()==url.resolvingSymlinksInPath() && !reader.locked {
                reader.attempt{try reader.load(url,preservingEditor:true)}
            }
        }
        let result=receipt?["answer"] as? String
        job.last=failed ? (desk.error ?? Provider.stopSummary(receipt,scheduled:true)):(result ?? "有新的候选")
        do{try updateJob(job,SpaceLog(source:job.recipient.label,action:failed ? "托付中断":"托付返回",detail:job.last,attention:failed))}
        catch{issue=error.localizedDescription}
    }
}
