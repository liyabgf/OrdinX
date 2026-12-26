import SwiftUI

// Separate from turn-bound reviews. Only the owner can release a budget.
struct Independent: Codable, Identifiable {
    enum Phase:String,Codable {case proposed,ready,sent,paused,done}
    let id:UUID
    let recipient:Recipient
    let direct:Bool
    var grant:UUID
    var goal:String
    var remaining:Int
    var phase:Phase = .proposed
    var note="等待本人确认"
    var result=""
    var files=[String:String]()
    var history=[Data]()
    var run=UUID()
    var live:Bool {phase == .ready || phase == .sent}
    var status:Object {["id":id.uuidString,"state":phase.rawValue,"remaining":remaining,"note":note]}
    static let tool:Object=["type":"function","function":["name":"workspace","description":"Private persistent text files. list/read/write/remove or run a saved offline JS file defining function handle(action,input,state){return JSONValue}. No IO. State is temporary. Use initial call list to discover previous work. Finish with a final answer.","parameters":["type":"object","additionalProperties":false,"required":["op"],"properties":["op":["type":"string","enum":["list","read","write","remove","run"]],"name":["type":"string"],"text":["type":"string"],"input":Object()]] ] as Object]
    @MainActor mutating func operation(_ args:Object,space:Space)async throws->Object {
        let op=args["op"] as? String
        if op=="list" {return ["files":files.keys.sorted()]}
        guard let name=args["name"] as? String,!name.isEmpty,name.utf8.count<=160 else{throw Problem("invalid file name")}
        if op=="write",let text=args["text"] as? String {
            var next=files;next[name]=text
            guard next.count<=256,try JSONEncoder().encode(next).count<=1048576 else{throw Problem("workspace full (1 MiB / 256 files)")}
            files=next;return ["saved":name]
        }
        guard let content=files[name] else{throw Problem("no such file")}
        switch op {
        case "read":return ["text":content]
        case "remove":files[name]=nil;return ["removed":name]
        case "run":return try await space.offline(content,args["input"],run)
        default:throw Problem("unknown operation")
        }
    }
    @MainActor mutating func accept(_ packet:Object,space:Space)async throws {
        // Rust steps exactly one already-debited response. All mutations are
        // speculative until EOF, a complete block and the host's run recheck.
        let child=Core(["desktop","."])
        let (events,pipe)=AsyncThrowingStream<Object,Error>.makeStream()
        try child.start(["op":"private_step","packet":packet],receive:{pipe.yield($0)},finish:{failure in
            if let failure {pipe.finish(throwing:Problem(failure))}else{pipe.finish()}
        })
        defer{try? child.input.fileHandleForWriting.close()}
        var copy=self
        var checkpoint:Object?
        for try await event in events {
            try Task.checkCancellation()
            guard checkpoint==nil else{throw Problem("重复步骤")}
            switch event["event"] as? String {
            case "workspace":
                guard let args=event["input"] as? Object else{throw Problem("缺少操作参数")}
                let response:Object
                do {
                    let output=try await copy.operation(args,space:space)
                    guard try encoded(output).count<=1100000 else{throw Problem("result too large")}
                    response=["result":output]
                }catch{response=["error":error.localizedDescription]}
                try Task.checkCancellation()
                try child.post(response)
            case "checkpoint":checkpoint=event["value"] as? Object
            default:throw Problem("未知的步骤事件")
            }
        }
        try Task.checkCancellation()
        if let answer=checkpoint?["answer"] as? String {
            copy.result=answer;copy.phase = .done;copy.note="已完成";copy.history=[]
        }else if let block=checkpoint?["block"] as? [Object] {
            copy.history += try block.map(encoded)
            guard copy.history.reduce(0,{$0+$1.count})<=4194304 else{throw Problem("上下文超限，未提交本步")}
            copy.phase = remaining>0 ? .ready:.paused;copy.note=remaining>0 ? "继续执行":"额度用完"
        }else{throw Problem("缺少步骤回执")}
        self=copy
    }
}

@MainActor extension Space {
    var independents:[Independent]{state.independent ?? []}
    func offline(_ code:String,_ input:Any?,_ run:UUID)async throws->Object {
        let worker=ProgramWorker(origins:[],routes:[],store:secrets){[weak self] in self?.agents[run] != nil}
        offlineWorkers[run]=worker
        defer{offlineWorkers[run]=nil;worker.stop()}
        try await worker.start(code,offline:true)
        try Task.checkCancellation()
        let packet=try await worker.run(["action":"run","input":input ?? NSNull()])
        return ["result":packet["result"] ?? NSNull()]
    }
    func saveAgent(_ a:Independent,attention:Bool=false)throws {
        guard independents.contains(where:{$0.id==a.id}) else{throw Problem("助手已移除")}
        try change(attention ? SpaceLog(source:a.recipient.label,action:"独立助手",detail:a.note,attention:true):nil){s in
            s.independent=s.independent?.map{$0.id==a.id ? a:$0}
        }
    }
    func assistant(_ args:Object,_ access:Access)throws->Object {
        guard !agentsUnavailable else{throw Problem("独立助手记录待核对")}
        let list=independents.filter{$0.grant==access.id && $0.recipient==access.recipient && $0.direct==access.forDirect}
        let action=args["action"] as? String
        if action=="list" {return ["assistants":list.map(\.status)]}
        if action=="propose" {
            guard let goal=args["body"] as? String,!goal.isEmpty,goal.utf8.count<=65536,
                  let calls=args["calls"] as? Int,(1...512).contains(calls),list.filter({$0.phase == .proposed}).count<16 else{throw Problem("请核对任务、调用额度或清理待确认请求")}
            var a=Independent(id:UUID(),recipient:access.recipient,direct:access.forDirect,grant:access.id,goal:goal,remaining:calls)
            if let id=args["id"] as? String {
                guard var old=list.first(where:{$0.id.uuidString==id && $0.phase == .done}) else{throw Problem("只能接续已完成的助手")}
                old.run=UUID();old.goal=goal;old.remaining=calls;old.phase = .proposed;old.note=a.note;a=old
                try saveAgent(a,attention:true)
            }else{
                try change(SpaceLog(source:a.recipient.label,action:"独立助手待确认",detail:"请在 OX 智能体任务中核对",attention:true)){$0.independent=independents+[a]}
            }
            return a.status
        }
        guard let a=list.first(where:{$0.id.uuidString==args["id"] as? String}) else{throw Problem("找不到助手")}
        if action=="pause",a.live {try haltAgent(a.id);return ["paused":true]}
        guard action=="status" else{throw Problem("操作无效")}
        var status=a.status;status["last_result"]=a.result;return status
    }
    func cancelAgent(_ run:UUID){
        agents.removeValue(forKey:run)?.cancel();offlineWorkers[run]?.stop()
    }
    func haltAgent(_ id:UUID,remove:Bool=false)throws {
        guard var a=independents.first(where:{$0.id==id}) else{return}
        if remove {try change{$0.independent?.removeAll{$0.id==id}}}
        else {
            a.note=a.phase == .sent ? "已暂停，上次请求可能计费":"已暂停"
            a.phase = .paused;try saveAgent(a)
        }
        cancelAgent(a.run)
    }
    func reconnectAgent(_ a:Independent)throws {
        guard var current=independents.first(where:{$0.id==a.id && $0.run==a.run && $0.phase == .done}),
              let grant=state.grants.first(where:{$0.recipient==a.recipient && $0.forDirect==a.direct}) else{throw Problem("请先授权原账户")}
        current.grant=grant.id;try saveAgent(current)
    }
    func approveAgent(_ snapshot:Independent,extra:Int=0)throws {
        guard let rooms,rooms.space===self,rooms.mode == .normal,loop != nil,
              var a=independents.first(where:{$0.id==snapshot.id && $0.run==snapshot.run && $0.grant==snapshot.grant && $0.phase==snapshot.phase && $0.goal==snapshot.goal}),
              a.phase == .proposed || a.phase == .paused,(0...512).contains(extra),(1...512).contains(a.remaining+extra),
              let access=state.grants.first(where:{$0.recipient==a.recipient && $0.forDirect==a.direct}),
              profiles.contains(where:{$0.recipient==a.recipient}) else{throw Problem("请确认正常启动、保存原账户、授权个人空间并核对剩余额度。")}
        _=try provider(for:a.recipient).validate()
        a.run=UUID();a.grant=access.id;a.remaining+=extra;a.phase = .ready;a.note="准备执行"
        try saveAgent(a);launchAgent(a)
    }
    func restoreAgents()throws {
        for var a in independents where a.phase == .sent {
            a.phase = .paused;a.note="上次请求结果不明，可能已计费；未自动重发"
            try saveAgent(a,attention:true)
        }
    }
    func launchAgent(_ a:Independent){
        guard a.phase == .ready,agents[a.run]==nil else{return}
        agents[a.run]=Task{[weak self] in await self?.driveAgent(a.run)}
    }
    private func validAgent(_ run:UUID)->Independent? {
        guard !Task.isCancelled,agents[run] != nil,let rooms,rooms.space===self,rooms.mode == .normal,loop != nil,
              let a=independents.first(where:{$0.run==run && $0.live}),
              state.grants.contains(where:{$0.id==a.grant && $0.recipient==a.recipient && $0.forDirect==a.direct}) else{return nil}
        return a
    }
    private func driveAgent(_ run:UUID)async {
        defer{agents[run]=nil}
        do {
            while var a=validAgent(run),a.phase == .ready,a.remaining>0 {
                let service=try provider(for:a.recipient)
                let messages:[Object]=[["role":"user","content":a.goal]] + (try a.history.map(object))
                a.remaining-=1;a.phase = .sent;a.note="等待模型"
                try saveAgent(a) // debit before sending, never retry an ambiguous request
                let packet=try await service.reply(["messages":messages,"tools":[Independent.tool]],automaticRetry:false,onRetry:{_ in},onText:{_ in})
                guard validAgent(run) != nil else{return}
                try await a.accept(packet,space:self)
                guard validAgent(run) != nil else{return}
                try saveAgent(a,attention:!a.live) // files and transcript commit together
                await Task.yield()
            }
        }catch{
            guard var a=validAgent(run) else{return}
            a.phase = .paused;a.note=error.localizedDescription+" · 已发请求可能计费"
            do{try saveAgent(a,attention:true)}catch{issue=error.localizedDescription}
        }
    }
}

struct IndependentRows:View {
    @ObservedObject var space:Space
    @ViewState var problem=""
    @ViewState var removing:UUID?
    func attempt(_ work:()throws->Void){do{try work();problem=""}catch{problem=error.localizedDescription}}
    var body:some View {
        if space.agentsUnavailable {Text("独立助手记录无法读取，原记录已保留，未启动助手。").foregroundStyle(.orange)}
        if !space.independents.isEmpty {
            Text("独立助手 · 对话结束后继续，正常启动自动接续。仅私有文本文件和离线 JS；同一授权下其他对话可取回结果。已发请求可能计费。恢复将绑定该账户当前授权。")
                .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(space.independents){a in
            VStack(alignment:.leading,spacing:6){
                Text((a.direct ? "小窗 · ":"项目 · ")+a.recipient.label+" · "+String(a.id.uuidString.prefix(8))).bold()
                Text(verbatim:a.recipient.address).font(.caption)
                Text(verbatim:a.goal).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                Text("\(a.note) · 余 \(a.remaining) 次 · \(a.files.count) 个文件").foregroundStyle(.secondary)
                if !a.result.isEmpty {DisclosureGroup("最近成果"){Text(verbatim:a.result).textSelection(.enabled)}}
                HStack{
                    if a.phase == .done && !space.state.grants.contains(where:{$0.id==a.grant}) {
                        Button("向原账户当前授权重新开放成果"){attempt{try space.reconnectAgent(a)}}
                    }
                    if a.live {Button("暂停"){attempt{try space.haltAgent(a.id)}}}
                    if a.phase == .proposed || a.phase == .paused {
                        Button(a.phase == .proposed ? "批准并启动":(a.remaining==0 ? "追加 1 次并恢复":"确认恢复")){
                            attempt{try space.approveAgent(a,extra:a.remaining==0 ? 1:0)}
                        }
                    }
                    if removing==a.id {
                        Button("确认删除全部文件",role:.destructive){attempt{try space.haltAgent(a.id,remove:true)}}
                        Button("取消"){removing=nil}
                    }else{Button("移除"){removing=a.id}}
                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(8)
        }
        if !problem.isEmpty {Text(verbatim:problem).foregroundStyle(.red)}
    }
}
