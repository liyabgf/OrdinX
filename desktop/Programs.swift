import Foundation
import SwiftUI
import WebKit

struct ProgramGrant:Codable {
    var usesNetwork:Bool {!origins.isEmpty || routes?.isEmpty==false}
    var networkReviewed:Bool?
    @MainActor var needsReview:Bool {
        usesNetwork && networkReviewed != true && Space.reviewLegacyNetworkWork
    }
    let entry:Kept
    let origins:Set<String>
    let interval:Int
    var routes:[ServiceRoute]?=nil
}

@MainActor final class ProgramWorker {
    private let channel=WorkerChannel()
    private var response:CheckedContinuation<Object,Error>?
    private var watchdog:Task<Void,Never>?
    private var transfer:Task<Void,Never>?
    private let origins:Set<String>
    private let routes:[ServiceRoute]
    private let store:SecretStore
    private let valid:()->Bool
    private var executing=false
    private(set) var calls=[String]()
    private(set) var failures=[String]()
    var running:Bool{channel.running}
    init(origins:Set<String>,routes:[ServiceRoute],store:SecretStore,valid:@escaping()->Bool){
        self.origins=origins;self.routes=routes;self.store=store;self.valid=valid
    }
    func start(_ code:String,offline:Bool=false)async throws{
        let contents=Bundle.main.bundleURL.appendingPathComponent("Contents")
        try channel.start(in:contents,limit:8*1024*1024){[weak self] packet in
            if let packet {self?.received(packet)}else{self?.stop()}
        }
        let result=try await exchange(["program":code,"drawing":offline])
        guard result["ready"] as? Bool==true else{throw Problem("程序启动失败")}
    }
    func run(_ packet:Object)async throws->Object{
        calls=[];failures=[]
        executing=true
        defer{executing=false}
        return try await exchange(packet)
    }
    private func exchange(_ packet:Object)async throws->Object{
        guard running,response==nil else{throw Problem("程序已停止或正在运行其他操作")}
        return try await withCheckedThrowingContinuation{reply in
            response=reply
            watchdog=Task{[weak self] in
                try? await Task.sleep(nanoseconds:100_000_000_000)
                if !Task.isCancelled{self?.stop("程序超时，外部结果需核对")}
            }
            write(packet)
        }
    }
    private func write(_ packet:Object){
        guard let bytes=try? encoded(packet),bytes.count<=8*1024*1024 else{stop("程序消息过大或无效");return}
        channel.send(bytes){[weak self] in self?.stop("程序通信中断")}
    }
    private func received(_ data:Data){
        guard let reply=response,let packet=try? object(data),valid() else{stop();return}
        if var req=packet["request"] as? Object{
            guard executing,transfer==nil else{stop("只能在按钮操作或定时调用中联网");return}
            req["op"]="request"
            transfer=Task{[weak self] in
                guard let self else{return}
                var answer:Object
                do{
                    try Task.checkCancellation()
                    guard valid() else{throw Problem("调用授权已撤销")}
                    let result:Object
                    let line:String
                    if let id=req["service"] as? String{
                        guard let route=routes.first(where:{$0.id.uuidString==id}) else{throw Problem("外部接口未授权")}
                        line=route.label
                        calls.append(line+" · 未确认")
                        result=try await route.fetch(req,store:store)
                    }else{
                        let url=try WebAddress.validated(req["url"] as? String ?? "")
                        let destination=WebAddress.origin(url)
                        guard origins.contains(destination) else{throw Problem("此程序未获准连接该地址")}
                        line=(req["method"] as? String ?? "GET")+" "+destination
                        calls.append(line+" · 未确认")
                        result=try await WebAddress.fetch(req,allowed:origins)
                    }
                    calls[calls.count-1]=line+" · HTTP "+String(result["status"] as? Int ?? 0)
                    if let code=result["status"] as? Int,!(200...299).contains(code){failures.append("HTTP "+String(code))}
                    answer=["result":result]
                }catch{failures.append(error.localizedDescription);answer=["failure":error.localizedDescription]}
                guard !Task.isCancelled,valid(),running else{stop();return}
                transfer=nil
                write(answer)
            }
            return
        }
        watchdog?.cancel();watchdog=nil;response=nil
        if let failure=packet["failure"] as? String {reply.resume(throwing:Problem(failure))}
        else{reply.resume(returning:packet)}
    }
    func stop(_ reason:String="程序已停止"){
        transfer?.cancel();transfer=nil
        watchdog?.cancel();watchdog=nil
        channel.stop()
        response?.resume(throwing:Problem(reason));response=nil
    }
}

@MainActor final class Programs:ObservableObject {
    static let shared=Programs()
    @Published private(set) var status=[String:String]()
    private var workers=[String:ProgramWorker]()
    private var timers=[String:Task<Void,Never>]()
    private var busy=Set<String>()
    @Published private(set) var suspended=false
    private var generation=UUID()
    func setSuspended(_ value:Bool){
        suspended=value
        if value {stopAll()}
    }
    func resumeScheduled(_ shelf:Shelf)async{
        let session=generation
        guard let items=try? shelf.heads() else{return}
        for item in items where item.program != nil && workers[item.address]==nil{
            guard !suspended,!Task.isCancelled,generation==session else{return}
            guard let grant=permission(item,shelf),grant.interval>=10,grant.interval<=86400 else{continue}
            if grant.needsReview {status[item.address]="已暂停 · 请核对程序设置";continue}
            do{_=try await launch(grant,shelf)}
            catch{if generation==session {status[item.address]="恢复失败 · "+error.localizedDescription}}
        }
    }
    func directory(_ item:Kept,_ shelf:Shelf)->URL{
        shelf.folder.deletingLastPathComponent().appendingPathComponent("Programs").appendingPathComponent(item.address)
    }
    func permission(_ item:Kept,_ shelf:Shelf)->ProgramGrant?{
        guard item.program != nil,!item.retired,
              let raw=try? Data(contentsOf:directory(item,shelf).appendingPathComponent("grant.json")),
              let grant=try? JSONDecoder().decode(ProgramGrant.self,from:raw),
              grant.entry==item,
              let current=try? shelf.heads().first(where:{$0.id==item.id}),current==item else{return nil}
        return grant
    }
    func enabled(_ item:Kept,_ shelf:Shelf) -> Bool {permission(item,shelf)?.needsReview==false}
    func activate(_ item:Kept,_ shelf:Shelf,sites:String,interval:Int=0,routes:[ServiceRoute]=[])async throws{
        guard !suspended else{throw Problem("程序已暂停") }
        let session=generation
        guard let code=item.program,!code.isEmpty,!item.retired,
              try shelf.heads().first(where:{$0.id==item.id})==item else{throw Problem("只可启用当前版本")}
        var origins=Set<String>()
        for site in sites.split(whereSeparator:{$0.isWhitespace || $0==","}){
            let url=try WebAddress.validated(String(site))
            guard (url.path.isEmpty || url.path=="/"),url.query==nil,url.fragment==nil else{throw Problem("只填写网站地址，不带查询和路径")}
            origins.insert(WebAddress.origin(url))
        }
        guard interval==0 || interval>=10 && interval<=86400 else{throw Problem("刷新间隔为 10 到 86400 秒")}
        let grant=ProgramGrant(networkReviewed:true,entry:item,origins:origins,interval:interval,routes:routes)
        let dir=directory(item,shelf)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        stop(item)
        let state=dir.appendingPathComponent("state.json")
        if !FileManager.default.fileExists(atPath:state.path),item.revision>1 {
            let previous=try shelf.all().filter{$0.id==item.id && $0.revision<item.revision}.sorted{$0.revision>$1.revision}
            for old in previous {
                guard old.program==item.program,!old.retired else{break}
                let existing=directory(old,shelf).appendingPathComponent("state.json")
                if FileManager.default.fileExists(atPath:existing.path){
                    try FileManager.default.copyItem(at:existing,to:state)
                    break
                }
            }
        }
        try JSONEncoder().encode(grant).write(to:dir.appendingPathComponent("grant.json"),options:.atomic)
        do{_=try await launch(grant,shelf)}
        catch{if session==generation {try? disable(item,shelf)};throw error}
    }
    private func launch(_ grant:ProgramGrant,_ shelf:Shelf)async throws->ProgramWorker{
        guard !suspended,!Task.isCancelled,!grant.needsReview else{throw Problem("程序已暂停")}
        let item=grant.entry,key=item.address
        guard let code=item.program else{throw Problem("缺少程序")}
        let worker=ProgramWorker(origins:grant.origins,routes:grant.routes ?? [],store:SecretStore(folder:shelf.folder.deletingLastPathComponent())){[weak self] in self?.enabled(item,shelf)==true}
        workers[key]=worker
        status[key]="正在启动"
        do{
            try await worker.start(code)
            guard workers[key]===worker,enabled(item,shelf) else{throw Problem("授权已更改")}
            status[key]="运行中"
            if grant.interval>0 {
                timers[key]?.cancel()
                timers[key]=Task{[weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds:UInt64(grant.interval)*1_000_000_000)
                        guard !Task.isCancelled,let self else{return}
                        if !self.enabled(item,shelf){self.stop(item);return}
                        if !self.busy.contains(key){
                            do{_=try await self.invoke(item,shelf,action:"tick",input:NSNull())}
                            catch{if !Task.isCancelled {self.stop(item);self.status[key]="定时操作中断 · "+error.localizedDescription};return}
                        }
                    }
                }
            }
            return worker
        }catch{worker.stop();if workers[key]===worker{workers[key]=nil};throw error}
    }
    func invoke(_ item:Kept,_ shelf:Shelf,action:String,input:Any)async throws->Any{
        guard !suspended,!Task.isCancelled else{throw Problem("程序已暂停")}
        let key=item.address
        guard let grant=permission(item,shelf) else{throw Problem("程序未启用，或此版本已撤回")}
        guard !grant.needsReview else{throw Problem("升级后已暂停，请先核对程序设置") }
        guard !action.isEmpty,busy.insert(key).inserted else{throw Problem("请等待上一次调用结束")}
        defer{busy.remove(key)}
        let dir=directory(item,shelf),stateFile=dir.appendingPathComponent("state.json")
        var state=Object()
        if FileManager.default.fileExists(atPath:stateFile.path){state=try object(Data(contentsOf:stateFile))}
        let worker:ProgramWorker
        if let existing=workers[key],existing.running{worker=existing}
        else{worker=try await launch(grant,shelf)}
        let event=dir.appendingPathComponent(UUID().uuidString+".event")
        var receipt:Object=["action":action,"time":Date().timeIntervalSince1970,"status":"未确认"]
        try encoded(receipt).write(to:event,options:.atomic)
        status[key]="正在执行 · "+action
        do{
            let reply=try await worker.run(["action":action,"input":input,"state":state])
            guard enabled(item,shelf),workers[key]===worker,let next=reply["state"] as? Object else{throw Problem("程序已停止或版本改变")}
            try encoded(next).write(to:stateFile,options:.atomic)
            receipt["sites"]=worker.calls
            let summary=worker.failures.isEmpty ? "已返回":("请求未成功 · "+worker.failures.joined(separator:"、"))
            receipt["status"]=summary
            try encoded(receipt).write(to:event,options:.atomic)
            status[key]=summary+" · "+action
            if !worker.failures.isEmpty {throw Problem(summary)}
            return reply["result"] ?? NSNull()
        }catch{
            if workers[key]===worker{status[key]="调用失败 · "+error.localizedDescription}
            if !worker.failures.isEmpty{receipt["status"]="请求未成功 · "+worker.failures.joined(separator:"、")}
            receipt["sites"]=worker.calls
            if worker.failures.isEmpty{receipt["status"]="调用未完成，外部结果需核对"}
            try? encoded(receipt).write(to:event,options:.atomic)
            throw error
        }
    }
    func history(_ item:Kept,_ shelf:Shelf)->[Object]{
        let files=(try? FileManager.default.contentsOfDirectory(at:directory(item,shelf),includingPropertiesForKeys:nil)) ?? []
        return files.filter{$0.pathExtension=="event"}.compactMap{try? object(Data(contentsOf:$0))}.sorted{($0["time"] as? Double ?? 0)>($1["time"] as? Double ?? 0)}
    }
    func stop(_ item:Kept){
        timers.removeValue(forKey:item.address)?.cancel()
        workers.removeValue(forKey:item.address)?.stop()
        status[item.address]="已停止"
    }
    func disable(_ item:Kept,_ shelf:Shelf)throws{
        stop(item)
        let path=directory(item,shelf).appendingPathComponent("grant.json")
        if FileManager.default.fileExists(atPath:path.path){try FileManager.default.removeItem(at:path)}
        status[item.address]="已停用"
    }
    func stopAll(){
        generation=UUID()
        status.removeAll()
        for task in timers.values{task.cancel()}
        for worker in workers.values{worker.stop()}
        workers.removeAll();timers.removeAll()
    }
}

struct ProgramPanel:View{
    let item:Kept
    let shelf:Shelf
    @ObservedObject var programs=Programs.shared
    @ViewState private var configuring=false
    @EnvironmentObject var d:Desk
    @ViewState private var selectedRoutes=[ServiceRoute]()
    @ViewState private var sites=""
    @ViewState private var interval=0
    @ViewState private var problem:String?
    @ViewState private var history=false
    @ViewState private var waiting=false
    var body:some View{
        HStack{
            Image(systemName:"terminal")
            let grant=programs.permission(item,shelf)
            Text(grant?.needsReview==true ? "升级后已暂停" : (programs.status[item.address] ?? (grant != nil ? "已授权 · 按需启动":"未启用"))).lineLimit(1)
            Spacer()
            Button("记录"){history=true}
            Button(grant != nil ? "程序设置":"启用程序"){
                sites=grant?.origins.sorted().joined(separator:" ") ?? ""
                interval=grant?.interval ?? 0
                selectedRoutes=(grant?.routes ?? []).filter{d.space.routes.contains($0)}
                configuring=true
            }
            if grant != nil{
                Button("停用",role:.destructive){do{try programs.disable(item,shelf)}catch{problem=error.localizedDescription}}
            }
        }.font(.callout)
        .sheet(isPresented:$configuring){
            VStack(alignment:.leading,spacing:12){
                Text(item.label).font(.title2.bold())
                Text("仅允许访问列出的网站。若只有页面变化，同一程序会沿用上版的运行数据。")
                ScrollView{Text(item.program ?? "").font(.system(.caption,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
                    .padding(10).background(.white)
                Text("允许访问的网站 · 留空即离线").fontWeight(.medium)
                TextField("https://example.org  多个地址以空格分开",text:$sites).textFieldStyle(.roundedBorder)
                Text("列出的网站可收到程序发送的内容，包括写请求。不要填写密钥。").foregroundStyle(.secondary)
                if !d.space.routes.isEmpty{
                    Menu("授权外部接口 · 已选 "+String(selectedRoutes.count)){
                        ForEach(d.space.routes){route in
                            Button((selectedRoutes.contains(route) ? "✓ ":"")+route.label){
                                if selectedRoutes.contains(route){selectedRoutes.removeAll{$0==route}}
                                else{selectedRoutes.append(route)}
                            }
                        }
                    }
                    Text("能调用此程序的模型也能间接使用所选接口。").font(.caption)
                }
                HStack{Text("应用运行时每隔");TextField("0",value:$interval,formatter:NumberFormatter()).frame(width:70);Text("秒调用 tick，重开后恢复。0 为关闭")}
                HStack{
                    Button("取消"){configuring=false}.disabled(waiting)
                    Spacer()
                    Button("允许这个版本运行"){
                        waiting=true
                        Task{
                            do{try await programs.activate(item,shelf,sites:sites,interval:interval,routes:selectedRoutes)}
                            catch{problem=error.localizedDescription}
                            waiting=false;configuring=false
                        }
                    }.disabled(waiting).buttonStyle(.borderedProminent)
                }
            }.padding(22).frame(width:590,height:540)
        }
        .sheet(isPresented:$history){
            VStack(alignment:.leading){
                Text("程序调用 · "+item.label).font(.title3)
                ScrollView{
                    ForEach(Array(programs.history(item,shelf).enumerated()),id:\.offset){row in
                        let receipt=row.element
                        HStack{
                            Text(Date(timeIntervalSince1970:receipt["time"] as? Double ?? 0).formatted())
                            Text(receipt["action"] as? String ?? "")
                            Spacer()
                            Text(receipt["status"] as? String ?? "")
                        }
                        ForEach(Array((receipt["sites"] as? [String] ?? []).enumerated()),id:\.offset){call in
                            Text(call.element).font(.caption).textSelection(.enabled)
                        }
                    }
                }
                Button("关闭"){history=false}
            }.padding(22).frame(width:535,height:400)
        }.alert("程序",isPresented:Binding(get:{problem != nil},set:{if !$0{problem=nil}})){
            Button("知道了"){problem=nil}
        }message:{Text(problem ?? "")}
    }
}

extension Version {
    func pairedScript(_ name:String)->String? {
        guard ["html","htm"].contains((name as NSString).pathExtension.lowercased()) else{return nil}
        let paired=(name as NSString).deletingPathExtension+".js"
        guard regular(paired) else{return nil}
        return try? String(contentsOf:files.appendingPathComponent(paired),encoding:.utf8)
    }
}
