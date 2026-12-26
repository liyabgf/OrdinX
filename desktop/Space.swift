import SwiftUI
import Darwin

// Durable host choices live outside projects. A grant belongs to one recipient and
// a particular generation. Revoking and reissuing never revives an in-flight call.
struct Recipient:Codable,Equatable {
    let name:String
    let address:String
    let account:UUID?
    init(_ provider:Provider)throws {
        account=provider.account
        name=provider.modelID
        address=try provider.endpoint().absoluteString
    }
    var label:String{name+" · "+(URL(string:address)?.host ?? "")+" · "+(account.map{String($0.uuidString.prefix(5))} ?? "旧版未绑定")}
}
struct Access:Codable,Identifiable {
    var id=UUID()
    let recipient:Recipient
    var directOnly:Bool?=nil
    var forDirect:Bool {directOnly==true}
    var works=false, decisions=false, history=false, publish=false
    var delegation:Bool?
    var items=[UUID]()
    var runnable:[String]?
    var routes:[UUID]?
    var folders=[LiveFolder]()
    var any:Bool{routes?.isEmpty==false || delegation==true || works || decisions || history || publish || !items.isEmpty || !folders.isEmpty || runnable?.isEmpty==false}
    func allows(_ item:Kept)->Bool{
        !item.retired && (items.contains(item.id) || (item.kind == .decision ? decisions:works) || (publish && item.joint==nil && item.creator==recipient))
    }
}
struct LiveFolder:Codable,Identifiable{
    var id=UUID()
    let path:String
    let device:Int, inode:UInt64
    init(_ url:URL)throws{
        path=url.resolvingSymlinksInPath().path
        var st=stat()
        guard lstat(path,&st)==0,st.st_mode & S_IFMT == S_IFDIR else{throw Problem("无法读取目录")}
        device=Int(st.st_dev);inode=st.st_ino
    }
    var title:String{URL(fileURLWithPath:path).lastPathComponent}
    func read(_ name:String,listing:Bool,offset:Int,entryLimit:Int?=nil)throws->Object{
        let parts=name.split(separator:"/",omittingEmptySubsequences:true)
        guard !name.hasPrefix("/"),!name.utf8.contains(0),parts.allSatisfy({$0 != ".." && $0 != "."}) else{throw Problem("仅限授权目录的相对路径")}
        var fd=open(path,O_DIRECTORY|O_NOFOLLOW|O_RDONLY|O_CLOEXEC)
        guard fd>=0 else{throw Problem("来源目录不可用")}
        defer{close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_ino==inode,Int(info.st_dev)==device else{throw Problem("来源目录已替换，请重新授权")}
        for (index,part) in parts.enumerated(){
            let directory=listing || index<parts.count-1
            let child=openat(fd,String(part),O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC|(directory ? O_DIRECTORY:0))
            guard child>=0 else{throw Problem("找不到文件，或路径包含链接")}
            close(fd);fd=child
        }
        if listing {
            guard let dir=fdopendir(dup(fd)) else{throw Problem("无法列目录")}
            defer{closedir(dir)}
            var names=[String]()
            while let record=readdir(dir){
                let n=withUnsafeBytes(of:record.pointee.d_name){String(decoding:$0.prefix{ $0 != 0 },as:UTF8.self)}
                if n=="." || n==".." || record.pointee.d_type==DT_LNK{continue}
                if let entryLimit,names.count>=entryLimit {throw Problem("目录过大")}
                names.append(n+(record.pointee.d_type==DT_DIR ? "/":""))
            }
            return ["entries":names.sorted(),"path":name]
        }
        guard fstat(fd,&info)==0,info.st_mode & S_IFMT==S_IFREG,info.st_nlink==1 else{throw Problem("仅可读取独立的普通文件")}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        guard offset>=0,offset<=info.st_size else{throw Problem("文件位置越界")}
        try handle.seek(toOffset:UInt64(offset))
        var bytes=try handle.read(upToCount:65536) ?? Data()
        if Int64(offset+bytes.count)<info.st_size{
            for _ in 0..<3 where String(data:bytes,encoding:.utf8)==nil {bytes.removeLast()}
        }
        guard let text=String(data:bytes,encoding:.utf8) else{throw Problem("需要 UTF-8 文本")}
        var end=stat()
        guard fstat(fd,&end)==0,end.st_size==info.st_size,end.st_mtimespec.tv_sec==info.st_mtimespec.tv_sec,end.st_mtimespec.tv_nsec==info.st_mtimespec.tv_nsec else{throw Problem("读取途中原件改变，请重读")}
        var result:Object=["path":name,"text":text,"offset":offset,"bytes":info.st_size,
                           "version":"\(info.st_ino)-\(info.st_mtimespec.tv_sec)-\(info.st_mtimespec.tv_nsec)-\(info.st_size)"]
        if offset+bytes.count<info.st_size{result["next"]=offset+bytes.count}
        return result
    }
}
struct SpaceLog:Codable,Identifiable {
    var id=UUID()
    var time=Date()
    var source:String
    var action:String
    var detail:String
    var attention=false
}
struct SpaceState:Codable{
    var autonomy:Autonomy?  // Legacy import only
    var agentMigrated:Bool?
    var profiles:[ModelProfile]?
    var routes:[ServiceRoute]?
    var scoped:[ScopedGrant]?
    var grants=[Access]()
    var left=[UUID](),right=[UUID]()
    var jobs=[Mandate]()
    var independent:[Independent]?
    var confirmed:[UUID]?
    var log=[SpaceLog]()
}
@MainActor final class Space:ObservableObject{
    let folder:URL
    // Only an absent default library at construction is eligible for first
    // creation. A disconnected existing volume must never be recreated here.
    private(set) var initialScope:String?
    private let mayCreate:Bool
    func projectScope()throws->String {
        if initialScope==nil,mayCreate {
            if try !AgentLocation.exists(folder) {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            }
            initialScope=try AgentHome.scope(folder)
        }
        guard let initialScope,try AgentHome.scope(folder)==initialScope else{throw Problem("资料库已改变，请核对原目录。")}
        return initialScope
    }
    var shelf:Shelf{Shelf(folder:folder.appendingPathComponent("Kept"))}
    var store:URL{folder.appendingPathComponent("Personal.json")}
    @Published private(set) var state=SpaceState()
    @Published var issue:String?
    private(set) var damaged=false
    // Preserve an unreadable assistant collection in place. Never interpret,
    // resume or overwrite it when saving unrelated settings or revocations.
    private var unreadableAgents:Any?
    var agentsUnavailable:Bool {unreadableAgents != nil}
    private func loadState(_ bytes:Data)throws {
        do {state=try JSONDecoder().decode(SpaceState.self,from:bytes)}
        catch {
            var fields=try object(bytes)
            guard let raw=fields.removeValue(forKey:"independent") else{throw error}
            state=try JSONDecoder().decode(SpaceState.self,from:encoded(fields))
            unreadableAgents=raw
            issue="独立助手记录无法读取，已保留并暂停。请核对原资料库。"
        }
    }
    @Published private(set) var agentHome:AgentHome?
    // First creation fills the current empty home. Attaching an existing
    // directory (even from nil), losing a binding or switching homes does not.
    private(set) var homeSession=UUID()
    func installHome(_ next:AgentHome?,creatingEmpty:Bool=false){
        if agentHome?.location != next?.location && !(creatingEmpty && agentHome?.location==nil) {
            homeSession=UUID()
        }
        agentHome=next
    }
    @Published var agentLoadError:String?
    var loop:Task<Void,Never>?
    var working=[UUID:Desk]()
    var agents=[UUID:Task<Void,Never>]()
    var offlineWorkers=[UUID:ProgramWorker]()
    var services=[UUID:Provider]()
    weak var rooms:Rooms?
    // Only pre-upgrade background work consults the old host preference.
    // Missing meant on. An unreadable file used to suspend network tools.
    static let reviewLegacyNetworkWork:Bool = {
        let url=Desk.hostStorage.appendingPathComponent("chat-web.json")
        do {
            guard try AgentLocation.exists(url) else{return false}
            return try !JSONDecoder().decode(Bool.self,from:Data(contentsOf:url))
        }catch{return true}
    }()
    init(_ folder:URL){
        self.folder=folder
        initialScope=try? AgentHome.scope(folder)
        mayCreate=folder.standardizedFileURL.path==Desk.hostStorage.standardizedFileURL.path && (try? AgentLocation.exists(folder))==false
        if FileManager.default.fileExists(atPath:store.path){
            do{try loadState(Data(contentsOf:store))}
            catch{issue="个人空间记录无法读取，保留原文件。";damaged=true}
        }
        // Apply before even a safe-mode resume or a library switch. The next
        // atomic change (including scheduler startup) persists the pauses.
        if Self.reviewLegacyNetworkWork {
            for i in state.jobs.indices {
                let job=state.jobs[i]
                guard job.networkReviewed != true,job.remaining>0 else{continue}
                let grant=state.grants.first{$0.id==job.grant}
                guard job.online || grant?.routes?.isEmpty==false || grant?.runnable?.isEmpty==false else{continue}
                state.jobs[i].paused=true
                state.jobs[i].networkReviewed=false
            }
        }
        loadAgentHome()
    }
    func change(_ event:SpaceLog?=nil,_ edit:(inout SpaceState)->Void={_ in})throws{
        guard !damaged else{throw Problem("请先恢复个人空间记录")}
        var updated=state
        edit(&updated)
        if agentHome != nil,folder.standardizedFileURL.path==Desk.hostStorage.standardizedFileURL.path {
            updated.agentMigrated=true
        }
        if let event{updated.log.insert(event,at:0)}
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var bytes=try JSONEncoder().encode(updated)
        if let unreadableAgents {
            guard updated.independent==nil else{throw Problem("请先恢复独立助手记录。")}
            var fields=try object(bytes)
            fields["independent"]=unreadableAgents
            bytes=try encoded(fields)
        }
        try bytes.write(to:store,options:.atomic)
        state=updated
        #if !PROBE
        let count=updated.log.filter(\.attention).count
        NSApp.dockTile.badgeLabel=count>0 ? String(count):nil
        #endif
    }
    func grant(_ provider:Provider,direct:Bool=false)->Access?{
        guard let recipient=try? Recipient(provider) else{return nil}
        return state.grants.first{$0.recipient==recipient && $0.forDirect==direct}
    }
    func authorize(_ draft:Access)throws{
        var access=draft
        access.id=UUID()
        let halted=independents.filter{$0.live && $0.recipient==access.recipient && $0.direct==access.forDirect}
        let affected=state.jobs.filter{!access.forDirect && $0.recipient==access.recipient}
        try change(SpaceLog(source:"我",action:access.any ? "更新访问范围":"撤销访问",detail:(access.forDirect ? "小窗 · ":"项目 · ")+access.recipient.label)){s in
            for i in s.jobs.indices where !access.forDirect && s.jobs[i].recipient==access.recipient{
                s.jobs[i].paused=true
            }
            s.independent=s.independent?.map{item in
                guard halted.contains(where:{$0.run==item.run}) else{return item}
                var next=item;next.phase = .paused;next.note="授权已改变，已发请求可能计费";return next
            }
            s.grants.removeAll{$0.recipient==access.recipient && $0.forDirect==access.forDirect}
            if access.any{s.grants.append(access)}
        }
        for item in halted {cancelAgent(item.run)}
        for job in affected {working[job.id]?.stop()}
    }
    func position(_ id:UUID)->String {
        state.left.contains(id) ? "left":(state.right.contains(id) ? "right":"shelf")
    }
    func move(_ id:UUID,by step:Int)throws{
        try change{state in
            if let i=state.left.firstIndex(of:id),state.left.indices.contains(i+step){state.left.swapAt(i,i+step)}
            if let i=state.right.firstIndex(of:id),state.right.indices.contains(i+step){state.right.swapAt(i,i+step)}
        }
    }
    func place(_ item:Kept,_ side:String,by:String="我")throws{
        guard ["left","right","shelf"].contains(side),item.kind != .decision,(!item.retired || side=="shelf") else{throw Problem("无效位置或项目")}
        let label=side=="left" ? "固定在左侧":(side=="right" ? "固定在右侧":"取消固定")
        try change(SpaceLog(source:by,action:label,detail:item.label)){s in
            s.left.removeAll{$0==item.id};s.right.removeAll{$0==item.id}
            if side=="left"{s.left.insert(item.id,at:0)}
            if side=="right"{s.right.insert(item.id,at:0)}
        }
    }
    func invoke(_ args:Object,grant:Access)async throws->Object{
        guard let current=state.grants.first(where:{$0.id==grant.id}),
              let id=args["id"] as? String,current.runnable?.contains(id)==true,
              let action=args["action"] as? String,!action.isEmpty,
              let entry=try shelf.heads().first(where:{$0.address==id && !$0.retired}),
              Programs.shared.enabled(entry,shelf) else{throw Problem("此版本未授权给模型运行")}
        let actor=current.recipient.label
        try change(SpaceLog(source:actor,action:"请求调用 "+entry.label,detail:action))
        try Task.checkCancellation()
        let value=try await Programs.shared.invoke(entry,shelf,action:action,input:args["input"] ?? NSNull())
        guard state.grants.contains(where:{$0.id==grant.id}) else{throw Problem("授权已改变，已发出的操作请核对程序记录")}
        return ["program":id,"result":value]
    }
    func perform(_ args:Object,accessID:UUID,recipient:Recipient,places:[Place])throws->Object{
        guard let access=state.grants.first(where:{$0.id==accessID && $0.recipient==recipient}) else{throw Problem("访问范围已改变")}
        let op=args["op"] as? String ?? "",id=args["id"] as? String ?? ""
        let offset=args["offset"] as? Int ?? 0
        if op=="assistant" {return try assistant(args,access)}
        let items=try shelf.heads().filter{access.allows($0)}
        let actor=recipient.label
        let item=items.first{$0.address==id}
        func log(_ action:String,_ detail:String,attention:Bool=false)throws{
            try change(SpaceLog(source:actor,action:action,detail:detail,attention:attention))
        }
        switch op{
        case "list":
            let q=args["query"] as? String ?? ""
            let matches=items.filter{q.isEmpty || ($0.title+"\n"+$0.body).localizedCaseInsensitiveContains(q)}
            var results:[Object]=matches.map{["id":$0.address,"title":$0.title,"kind":$0.kind.rawValue,"position":position($0.id)]}
            for route in routes where access.routes?.contains(route.id)==true{
                results.append(["kind":"service","id":route.id.uuidString,"title":route.title,"method":route.method,"url":route.url])
            }
            if let runnable=access.runnable{
                for app in try shelf.heads() where runnable.contains(app.address) && Programs.shared.enabled(app,shelf){
                    results.append(["kind":"callable","id":app.address,"title":app.title])
                }
            }
            results += access.folders.map{["id":$0.id.uuidString,"kind":"folder","title":$0.title]}
            if access.history{
                let (events,missing)=try Activity.load(places)
                for record in events where q.isEmpty || (record.title+record.place.title).localizedCaseInsensitiveContains(q) {
                    results.append(["kind":"activity","title":record.title,"project":record.place.title,"state":record.state,"version":record.number,"changes":record.changes])
                }
                if !missing.isEmpty {results.append(["unavailable":missing])}
            }
            try log("查找个人空间","返回 \(results.count) 项")
            return ["items":results,"can_publish":access.publish]
        case "read":
            guard let item else{throw Problem("此版本不可用")}
            try log("读取"+item.kind.rawValue,item.label)
            var result=try WebAddress.chunk(item.body,offset:offset)
            result["title"]=item.title;result["id"]=item.address
            result["program"]=item.program;result["page_state"]=item.pageState
            return result
        case "history":
            guard let item else{throw Problem("此版本不可用")}
            let events=Programs.shared.history(item,shelf)
            try log("读取程序记录",item.label+" · "+String(events.count)+" 次")
            return ["id":id,"events":events]
        case "file","files":
            guard let root=access.folders.first(where:{$0.id.uuidString==id}) else{throw Problem("目录未授权")}
            let path=args["path"] as? String ?? ""
            let result=try root.read(path,listing:op=="files",offset:offset)
            try log("查阅原件",root.title+"/"+path+" "+(result["version"] as? String ?? ""))
            return result
        case "layout":
            guard access.publish,let item else{throw Problem("未获布置权限")}
            let side=args["position"] as? String ?? ""
            try place(item,side,by:actor)
            return ["id":id,"position":side]
        case "publish":
            guard access.publish,let title=args["title"] as? String,let body=args["body"] as? String,
                  let kind=args["kind"] as? String,["page","text"].contains(kind) else{throw Problem("需要创建权限和标题、类型、内容")}
            let side=args["position"] as? String
            guard side==nil || ["left","right","shelf"].contains(side!) else{throw Problem("位置无效")}
            var next=Kept(kind:kind=="page" ? .page:.text,title:title,body:body,origin:actor)
            if !id.isEmpty{
                guard let item,item.joint==nil,item.creator==recipient,item.kind==next.kind else{throw Problem("只能更新自己创建且主人未接手的最新作品")}
                next.id=item.id;next.revision=item.revision
            }
            next.program=kind=="page" ? args["program"] as? String:nil
            if let item,item.body==body{next.pageState=item.pageState}
            next.creator=recipient
            let saved=try shelf.save(next)
            if let item{Programs.shared.stop(item)}
            try log("保存作品",saved.label)
            if let side{try place(saved,side,by:actor)}
            return ["id":saved.address,"position":position(saved.id),"program_enabled":false]
        case "schedule":
            guard let body=args["body"] as? String,!body.isEmpty else{throw Problem("缺少托付内容")}
            if !id.isEmpty && !access.folders.contains(where:{$0.id.uuidString==id}) {throw Problem("目录未授权")}
            let offer=JobOffer(id:UUID(),source:recipient,body:body,minutes:args["minutes"] as? Int ?? 60,
                count:args["count"] as? Int ?? 1,calls:args["calls"] as? Int ?? 12,
                folder:UUID(uuidString:id),path:args["path"] as? String ?? "")
            return ["suggestion":try object(JSONEncoder().encode(offer)),"started":false]
        case "notify":
            guard let body=args["body"] as? String,!body.isEmpty else{throw Problem("缺少提醒内容")}
            try log("有事请你看",body,attention:true)
            return ["in_app":true]
        default:throw Problem("未知操作")
        }
    }
}
