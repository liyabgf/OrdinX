import Foundation

// A binding survives turns, not a change of account or workspace.
// Authority belongs to each send offer, not to the connection.
// It never resolves "whatever is active" when a delayed click arrives.
@MainActor final class PanelSession {
    private static let directChecks:OperationQueue={
        let queue=OperationQueue();queue.name="OrdinX.direct.panel";queue.maxConcurrentOperationCount=1
        return queue
    }()
    private weak var desk:Desk?
    private let project:ProjectScope?
    var direct:Bool {project==nil}
    private let library:String
    private let page:UUID?
    private let identity:DirectTarget
    private let homeSession:UUID
    private enum Target:Equatable {
        case direct(DirectTarget,Int)
        case project(ProjectTarget)
    }
    func retire(){target=nil;offer=UUID();receipts.removeAll()}
    private var target:Target?
    private var offer=UUID()
    private var receipts=[UUID:PanelAck]()
    init(_ d:Desk,project:ProjectScope?=nil)throws {
        guard let rooms=d.rooms,rooms.started,d.isDirect == (project==nil) else{throw Problem("请核对会话。")}
        desk=d;self.project=project;identity=d.directTarget
        homeSession=rooms.space.homeSession
        library=try rooms.space.projectScope()
        page=d.isDirect ? nil:rooms.activation
        guard valid else{throw Problem("请核对模型、权限和运行状态。")}
    }
    var valid:Bool {
        guard let d=desk,let rooms=d.rooms,rooms.mode != .paused,!d.background,!d.temporary,
              rooms.space.homeSession==homeSession,rooms.space.initialScope==library,
              let recipient=identity.recipient,(try? Recipient(d.provider))==recipient,
              d.provider.account==identity.account else{return false}
        if let project {
            return rooms.mode == .normal && rooms.active===d && rooms.activation==page &&
                d.loadedLocation==project.project && project.library==library && project.recipient==recipient
        }
        return d.isDirect && d.root==nil
    }
    func owns(_ d:Desk)->Bool {desk===d && valid}
    // Use the library checked by checkLocation, without synchronous disk I/O
    // on every frame. Commit still resolves the full target independently.
    private func currentAgent(_ d:Desk)->UUID? {
        guard let recipient=identity.recipient,d.space.agentHome?.location != nil,
              d.space.profiles.contains(where:{$0.recipient==recipient}) else{return nil}
        return d.space.agentHome?.grants[library]?.first{$0.recipient==recipient && $0.forDirect==direct}?.id
    }
    private func destination(_ d:Desk)->Target {
        d.isDirect ? .direct(d.directTarget,d.dialogue.count):.project(d.projectTarget)
    }
    // Never probe a project volume from the main-thread polling loop.
    func checkLocation()async throws {
        guard let d=desk,valid else{throw Problem("已断开")}
        let folder=d.space.folder,key=library,location=project?.project
        let agent=currentAgent(d) == nil ? nil:d.space.agentHome?.location
        try await ProjectIO.run(direct ? Self.directChecks:ProjectIO.identity){_ in
            guard try AgentHome.scope(folder)==key else{throw Problem("资料库已改变")}
            try location?.check();try agent?.check()
        }
        guard valid else{throw Problem("已断开")}
    }
    private func restriction(_ d:Desk)->String? {
        if identity.recipient?.name.isEmpty != false {return "请从 OX 设置模型"}
        if d.isDirect {
            if d.pendingRecovery {return "请先到 OX → 和我说话 → 恢复，核对中断任务"}
            if d.directReference != nil || d.dialogueUnreadable || d.draftSaveError != nil || d.direct.issue != nil || d.error != nil {return "请先到 OX → 和我说话核对引用、记录或错误"}
            if d.busy || d.finishing {return "请等当前操作结束"}
        }else{
            if let issue=d.textRestriction {return issue}
            if d.rooms?.navigation != nil {return "正在切换项目"}
            if !d.goal.isEmpty {return "请先在项目窗口处理草稿"}
        }
        return nil
    }
    // Only the fixed owner composer can issue PanelSend. Revalidate its
    // original offer at commit; no suspension between validation and submit.
    func send(_ event:PanelSend)throws->PanelAck {
        if let saved=receipts[event.event] {return saved}
        guard receipts.count<4096 else{throw Problem("请重新连接")}
        let denied=PanelAck(event:event.event,accepted:false)
        receipts[event.event]=denied
        guard !Task.isCancelled,let d=desk,let frozen=target,event.offer==offer,owns(d),
              frozen==destination(d),restriction(d)==nil,event.text.utf8.count<=PanelSend.limit,
              !event.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              (try? d.space.projectScope())==library else{return denied}
        do {
            switch frozen {
            case .direct(let t,_):
                try d.submit(event.text,native:t)
                d.saveDirect()
            case .project(let t):try d.submitProject(event.text,at:t)
            }
        }catch{return denied} // Do not forward local paths or credentials.
        let ack=PanelAck(event:event.event,accepted:true)
        receipts[event.event]=ack
        return ack
    }
    func snapshot()throws->PanelChat {
        guard let d=desk,valid else{throw Problem("会话已断开")}
        let live=d.makeDirectTarget(agent:currentAgent(d))
        let next:Target=d.isDirect ? .direct(live,d.dialogue.count):.project(d.makeProjectTarget(live))
        if next != target {target=next;offer=UUID()}
        var label="直连 · 小窗"
        if case .project(let t)=next {label="项目 · \(Self.tail(d.heading,128)) · v\(t.input)"}
        label+=" · "+Self.tail(identity.recipient?.label ?? "未设置",320)
        if live.agent != nil {label+=" · 自主空间"}
        if live.access != nil {label+=" · 个人资料"}
        let running=d.engine != nil
        var status=running ? Self.tail(d.phase,256):"已连接"
        if !d.waiting.isEmpty {status+=" · \(d.waiting.count) 条补充待收录"}
        if let run=d.engine?.runID {status+=" · \(run.uuidString.prefix(8))"}
        var lines=[String](),budget=6000
        func add(_ who:String,_ text:String){
            let part=Self.tail(text,budget)
            lines.append(who+"　"+part);budget-=part.utf8.count
        }
        if !d.stream.text.isEmpty {add("OrdinX",d.stream.text)}
        if d.isDirect && !running {
            for line in d.dialogue.suffix(8).reversed() {
                guard budget>0,line.belongs(to:live) else{break}
                add(line.role=="user" ? "我":"OrdinX",line.text)
            }
            if let last=d.messages.last,last.kind == .stopped {status=last.sharedBody}
        }else{
            for line in d.messages.suffix(48).reversed() {
                if lines.count>=8 || budget<=0 {break}
                if [Line.Kind.user,.answer,.preface].contains(line.kind) {add(line.who,line.body)}
                if line.kind == .stopped || line.kind == .interrupted {add(line.who,line.sharedBody)}
                if d.isDirect && line.kind == .user {break}
            }
        }
        return PanelChat(offer:offer,destination:label,full:live.full != nil,running:running,status:status,
                         restriction:restriction(d),transcript:lines.reversed().joined(separator:"\n\n"))
    }
    private static func tail(_ text:String,_ bytes:Int)->String {
        text.utf8.count<=bytes ? text:"…"+String(decoding:text.utf8.suffix(bytes),as:UTF8.self)
    }
}
