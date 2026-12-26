import SwiftUI
import CryptoKit

// Authority is held by Space. The model never supplies the project's identity,
// recipient, a filesystem path, or a replacement destination.
struct ProjectScope:Codable,Equatable {
    let library:String
    let project:AgentLocation
    let recipient:Recipient
    init(_ space:Space,_ root:URL,_ provider:Provider)throws {
        library=try AgentHome.scope(space.folder)
        project=try AgentLocation(root)
        recipient=try Recipient(provider)
    }
}
struct ScopedGrant:Codable,Identifiable,Equatable {
    let id:UUID
    let scope:ProjectScope
    let title:String
    enum Resource:Codable,Equatable {
        case text(String,String) // exact revision and digest
        case service(ServiceRoute,String) // bound endpoint and exact input digest
    }
    let resource:Resource
    var operation:String {
        switch resource {
        case .text:return "读取并交给该模型"
        case .service(let route,_):return route.method+" · "+route.url+" · 仅原参数"
        }
    }
    static func digest(_ data:Data)->String {Data(SHA256.hash(data:data)).base64EncodedString()}
    static func payload(_ input:Any)throws->Data {
        try JSONSerialization.data(withJSONObject:input,options:[.fragmentsAllowed,.sortedKeys])
    }
}
@MainActor extension Space {
    var projectGrants:[ScopedGrant]{state.scoped ?? []}
    func revokeScoped(_ id:UUID)throws {
        guard let grant=projectGrants.first(where:{$0.id==id}) else{return}
        try change(SpaceLog(source:"我",action:"撤销项目授权",detail:grant.title)){$0.scoped?.removeAll{$0.id==id}}
        for desk in rooms?.projects ?? [] where desk.usedScopes.contains(id){desk.stop()}
    }
    func validate(_ grant:ScopedGrant,scope:ProjectScope,input:Any)throws->String? {
        guard grant.scope==scope,try AgentHome.scope(folder)==scope.library else{throw Problem("项目或接收方不匹配")}
        guard try AgentLocation(scope.project.url)==scope.project else{throw Problem("项目已改变")}
        switch grant.resource {
        case .text(let address,let digest):
            guard let item=try shelf.heads().first(where:{$0.address==address && !$0.retired && $0.kind == .text}),
                  digest==ScopedGrant.digest(Data(item.body.utf8)) else{throw Problem("文字已更新或撤回，请重新选择")}
            return item.body
        case .service(let route,let digest):
            guard routes.contains(route),try ScopedGrant.digest(ScopedGrant.payload(input))==digest else{throw Problem("接口或参数已改变")}
            return nil
        }
    }
}

struct ScopePrompt:Identifiable {
    let id=UUID()
    let scope:ProjectScope
    let run:UUID
    let reason:String
    let service:Bool
    let input:Any
    let choices:[ScopedGrant]
    let reply:CheckedContinuation<ScopedGrant?,Never>
}
@MainActor extension Desk {
    func currentScope(_ run:UUID)throws->ProjectScope {
        guard let rooms,rooms.space===space,rooms.projects.contains(where:{$0===self}),
              !background,!temporary,!isDirect,let root,engine?.runID==run,!stopping,runReceipt==nil,
              let scope=runScope,try ProjectScope(space,root,provider)==scope else{throw Problem("本轮项目授权已失效")}
        try checkRunIdentity()
        return scope
    }
    func resolveScope(_ prompt:ScopePrompt,_ choice:ScopedGrant?=nil,project:Bool=false){
        guard scopePrompt?.id==prompt.id else{return}
        scopePrompt=nil
        var result:ScopedGrant?
        defer{prompt.reply.resume(returning:result)}
        guard let choice,prompt.choices.contains(choice) else{return}
        attempt{
            guard rooms?.active===self,let scope=try? currentScope(prompt.run),scope==prompt.scope else{throw Problem("项目已切换，请重新申请。")}
            _=try space.validate(choice,scope:scope,input:prompt.input)
            if project,let existing=space.projectGrants.first(where:{$0.scope==scope && $0.resource==choice.resource}) {
                result=existing
                return
            }
            if project {
                try space.change(SpaceLog(source:"我",action:"允许此项目 · "+choice.operation,detail:choice.title)){s in
                    s.scoped=(s.scoped ?? [])+[choice]
                }
            }else{turnScopes.append(choice)}
            result=choice
        }
    }
    func clearScopes(){
        if let prompt=scopePrompt {resolveScope(prompt)}
        runScope=nil;turnScopes=[];usedScopes=[]
    }
    // New, ordinary joint works use the existing shelf and version checks.
    // No path from this catalog to old material, decisions, live data or execution.
    private func jointWork(_ args:Object,scope:ProjectScope)throws->Object {
        let op=args["op"] as? String ?? ""
        guard !space.damaged else{throw Problem("请先恢复资料库记录")}
        let works=try shelf.heads().filter{!$0.retired && $0.kind != .decision && $0.joint==scope && $0.creator==scope.recipient}
        if op=="joint_list" {return ["items":works.map{["id":$0.address,"title":$0.title,"kind":$0.kind.rawValue]}]}
        let key=args["id"] as? String
        let item=works.first{$0.address==key}
        if op=="joint_read" {
            guard let item else{throw Problem("作品不可用")}
            return try WebAddress.chunk(item.body,offset:args["offset"] as? Int ?? 0)
        }
        guard op=="joint_save",key==nil || item != nil,let title=args["title"] as? String,
              let body=args["body"] as? String,let kind=args["kind"] as? String,["text","page"].contains(kind) else{throw Problem("请指定新作品或当前项目的有效版本")}
        var next=Kept(kind:kind=="page" ? .page:.text,title:title,body:body,origin:"共同作品 · "+scope.recipient.label,creator:scope.recipient,joint:scope)
        if let item {
            guard item.kind==next.kind,item.program==nil,item.pageState==nil else{throw Problem("作品已改变，请另存")}
            next.id=item.id;next.revision=item.revision
        }
        let saved=try shelf.save(next)
        try space.change(SpaceLog(source:scope.recipient.label,action:"保存共同作品",detail:saved.label))
        return ["id":saved.address,"program_enabled":false]
    }
    func requestScope(_ args:Object,run:UUID)async throws->Object {
        let scope=try currentScope(run)
        let op=args["op"] as? String ?? ""
        if op.hasPrefix("joint_"){return try jointWork(args,scope:scope)}
        let existing=(turnScopes+space.projectGrants).filter{$0.scope==scope}
        if op=="project_permissions" {
            return ["permissions":existing.map{["id":$0.id.uuidString,"title":$0.title,"operation":$0.operation]}]
        }
        let service=op=="request_service"
        let input:Any=service ? (args["input"] ?? NSNull()):NSNull()
        let grant:ScopedGrant
        if let key=args["id"] as? String {
            guard let found=existing.first(where:{$0.id.uuidString==key}) else{throw Problem("未授权或已撤销")}
            grant=found
        }else{
            guard let reason=args["reason"] as? String,!reason.isEmpty,reason.count<=600,
                  rooms?.active===self,scopePrompt==nil,rooms?.all.contains(where:{$0.runningFullAccess != nil}) != true else{throw Problem("请在前台项目说明原因，完全权限任务运行时不能申请")}
            let choices:[ScopedGrant]
            if service {
                let bytes=try ScopedGrant.payload(input)
                guard bytes.count<=4096 else{throw Problem("请缩短请求参数以便核对")}
                choices=space.routes.map{ScopedGrant(id:UUID(),scope:scope,title:$0.title,resource:.service($0,ScopedGrant.digest(bytes)))}
            }else{
                choices=try shelf.heads().filter{!$0.retired && $0.kind == .text}.map{
                    ScopedGrant(id:UUID(),scope:scope,title:$0.label,resource:.text($0.address,ScopedGrant.digest(Data($0.body.utf8))))
                }
            }
            guard !choices.isEmpty else{throw Problem("没有可供本人选择的资源")}
            phase="等待本人确认权限"
            let selected=await withCheckedContinuation{reply in
                scopePrompt=ScopePrompt(scope:scope,run:run,reason:reason,service:service,input:input,choices:choices,reply:reply)
            }
            guard let selected else{throw Problem("未获本人允许")}
            grant=selected
        }
        try Task.checkCancellation()
        let current=try currentScope(run)
        guard (turnScopes+space.projectGrants).contains(grant) else{throw Problem("授权已撤销")}
        let body=try space.validate(grant,scope:current,input:input)
        guard service==(body==nil) else{throw Problem("操作未授权")}
        usedScopes.insert(grant.id)
        try space.change(SpaceLog(source:scope.recipient.label,action:grant.operation,detail:grant.title))
        var result:Object
        if let body {result=try WebAddress.chunk(body,offset:args["offset"] as? Int ?? 0)}
        else if case .service(let route,_)=grant.resource {
            // A one-turn approval is not a reusable payment or write token.
            let single=turnScopes.contains(grant)
            if single {turnScopes.removeAll{$0.id==grant.id}}
            result=try await route.fetch(["input":input],store:space.secrets)
            guard try currentScope(run)==scope,(single || space.projectGrants.contains(grant)),space.routes.contains(route) else{throw Problem("授权已改变，请核对已发送的请求")}
        }else{throw Problem("操作不匹配")}
        if (turnScopes+space.projectGrants).contains(grant){result["permission"]=grant.id.uuidString}
        return result
    }
}

struct ScopeCard:View {
    @ObservedObject var desk:Desk
    let prompt:ScopePrompt
    @ViewState private var selected:UUID?
    @ViewState private var share=false
    var body:some View {
        let choice=prompt.choices.first{$0.id==selected}
        VStack(alignment:.leading,spacing:14){
            Text(prompt.service ? "允许发送这份请求？":"允许读取一份文字？").font(.title2.bold())
            Text(verbatim:"项目："+prompt.scope.project.path+"\n模型："+prompt.scope.recipient.label+"\n"+prompt.scope.recipient.address).textSelection(.enabled)
            Text("模型说明").font(.headline)
            ScrollView{Text(verbatim:prompt.reason).frame(maxWidth:.infinity,alignment:.leading)}.frame(maxHeight:75)
            Picker("由你选择",selection:$selected){
                Text("请选择…").tag(UUID?.none)
                ForEach(prompt.choices){item in Text(verbatim:item.title+" · "+item.operation+" · "+String(item.id.uuidString.prefix(6))).tag(Optional(item.id))}
            }
            if prompt.service {
                Text(verbatim:choice?.operation ?? "请核对接口、方法和以下参数")
                ScrollView{Text(verbatim:String(decoding:(try? ScopedGrant.payload(prompt.input)) ?? Data(),as:UTF8.self)).textSelection(.enabled)}.frame(height:100)
                Text("使用该接口绑定的凭据。请求可能产生费用或修改账户。仅本次只发一次；项目授权允许重复发送相同参数。")
            }else if let choice,let body=try? desk.space.validate(choice,scope:prompt.scope,input:prompt.input){
                ScrollView{Text(verbatim:body).textSelection(.enabled)}.frame(height:100)
            }
            Toggle("我同意将结果交给上述模型（可能在云端）并保留在项目历史中",isOn:$share)
                .onChange(of:selected){_,_ in share=false}
            Text("已有权限仍有效，例如网页查询可带出内容。项目历史可由后续模型读取，撤销无法收回已交出的内容。临时读取到本轮结束。")
                .foregroundStyle(.secondary)
            HStack{
                Button("拒绝"){desk.resolveScope(prompt)}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("仅本次"){desk.resolveScope(prompt,choice)}.disabled(choice==nil || !share)
                Button("此项目允许"){desk.resolveScope(prompt,choice,project:true)}.disabled(choice==nil || !share)
            }
        }.padding(24).frame(width:560).interactiveDismissDisabled()
    }
}
