import SwiftUI

// Same wire keys as the project request. Unknown dimensions and malformed
// generations cannot silently become an unprivileged match.
struct ConversationScope:Equatable,Codable,Sendable {
    let model,endpoint:String
    let account:UUID
    let access,agent,full:UUID?
    enum CodingKeys:String,CodingKey,CaseIterable {
        case model,endpoint,account,access="access_id",agent="agent_grant",full="full_access_id"
    }
    static func read(_ fields:Object?)->Self? {
        guard let fields,Set(fields.keys).isSubset(of:Set(CodingKeys.allCases.map(\.rawValue))),
              fields.values.allSatisfy({$0 is String}),let data=try? encoded(fields) else{return nil}
        return try? JSONDecoder().decode(Self.self,from:data)
    }
    func apply(to packet:inout Object,space:Object?)throws {
        var fields=try object(JSONEncoder().encode(self))
        // The core obtains the space grant from the live binding, not a second claim.
        fields.removeValue(forKey:CodingKeys.agent.rawValue)
        guard (space?["grant"] as? String)==agent?.uuidString else{throw Problem("自主空间授权已变化。")}
        packet.merge(fields){_,new in new}
        packet["agent_space"]=space
    }
}

// Freeze the destination when the owner starts typing. A completed run, another
// account, a different baseline, or a reissued grant requires a visible rebind.
struct DirectTarget:Equatable {
    let desk:ObjectIdentifier
    let root:URL?
    let run:UUID?
    let account:UUID
    let recipient:Recipient?
    let scope:ConversationScope?
    var access:UUID? {scope?.access}
    var agent:UUID? {scope?.agent}
    var full:UUID? {scope?.full}
    let base:Int
    let latest:Int
    let source:Int
}
struct DirectDraft {
    var text=""
    var target:DirectTarget?
    var source:Int?
    var issue:String?
}
@MainActor extension Desk {
    var directTarget:DirectTarget {makeDirectTarget(agent:agentGrant)}
    func conversationScope(agent:UUID?)->ConversationScope? {
        guard let endpoint=try? provider.endpoint().absoluteString else{return nil}
        return ConversationScope(model:provider.modelID,endpoint:endpoint,account:provider.account,
            access:temporary ? nil:space.grant(provider,direct:isDirect)?.id,agent:agent,full:fullAccessID)
    }
    func makeDirectTarget(agent:UUID?)->DirectTarget {
        let running=engine != nil
        return DirectTarget(desk:selfID,root:root,run:engine?.runID,account:provider.account,
                            recipient:try? Recipient(provider),scope:conversationScope(agent:agent),
                            base:running ? 0:base,latest:running ? 0:(versions.first?.id ?? 0),
                            source:running ? 0:(direct.source ?? base))
    }
    func editDirect(_ text:String){
        if text.isEmpty {direct.target=nil}
        else if direct.text.isEmpty {direct.target=directTarget}
        direct.text=text
        direct.issue=nil
        saveDirect()
    }
    func bindDirect(source:Int?=nil){
        direct.source=source
        direct.target=direct.text.isEmpty ? nil:directTarget
        direct.issue=nil
    }
    func checkDirect(_ target:DirectTarget)throws{
        guard let rooms,rooms.directDesk===self,rooms.all.contains(where:{$0===self}),
              !background,directTarget==target else{throw Problem("直连状态已改变，请核对当前对话。")}
    }
    func submitDirect(_ target:DirectTarget)throws{
        try checkDirect(target)
        guard direct.target==target else{throw Problem("任务或账户已变化，请先确认发送目标。")}
        guard !busy,!finishing else{
            throw Problem("请等当前操作结束。")
        }
        try submit(direct.text,native:target)
        directReference=nil
        direct=DirectDraft()
        saveDirect()
    }
    func stopDirect(_ target:DirectTarget)throws{
        try checkDirect(target)
        guard target.run != nil,!stopping else{throw Problem("运行已经结束或正在停止。")}
        stop()
    }
    // Do not silently turn an unconfirmed supplement into a brand new turn.
    func returnUnconfirmed(_ pending:ArraySlice<String>,native:Bool){
        guard !pending.isEmpty else{return}
        let text=(Array(pending)+[native ? direct.text:goal]).filter{!$0.isEmpty}.joined(separator:"\n")
        if !native {
            goal=text
            scheduleRemember()
        }else{
            direct.text=text
            direct.target=nil
            saveDirect()
            let check=Provider.stoppedBeforeTools(runReceipt) ? "请核对内容和接收方。":"重发前请先核对记录和外部结果。"
            direct.issue="已将 \(pending.count) 条文字放回小窗。"+check
        }
    }
}


struct DirectLine:Codable {
    let role:String
    let text:String
    let account:UUID
    let access:UUID?
    let agent:UUID?
    var full:UUID?=nil
    var model:String?=nil
    var endpoint:String?=nil
    func belongs(to target:DirectTarget)->Bool {
        guard let scope=target.scope else{return false}
        // Legacy lines used an account UUID that rotates on model/endpoint change.
        guard (model==nil && endpoint==nil) || (model==scope.model && endpoint==scope.endpoint) else{return false}
        return ConversationScope(model:model ?? scope.model,endpoint:endpoint ?? scope.endpoint,
            account:account,access:access,agent:agent,full:full)==scope
    }
}

// Preserve the flat on-disk keys, but require the complete frozen scope for new lines.
extension DirectLine {
    init(role:String,text:String,scope:ConversationScope){
        self.init(role:role,text:text,account:scope.account,access:scope.access,agent:scope.agent,
                  full:scope.full,model:scope.model,endpoint:scope.endpoint)
    }
}

@MainActor extension Desk {
    var isDirect:Bool {rooms?.directDesk === self}
    var canEditModel:Bool {!locked && (rooms == nil || isDirect || rooms?.active === self)}
    var directHome:URL {storage.appendingPathComponent("Direct",isDirectory:true)}
    func prepareDirect()throws {
        try FileManager.default.createDirectory(at:directHome,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    }
    func rememberModel()throws {
        guard isDirect else{try remember();return}
        try prepareDirect()
        try JSONEncoder().encode(provider.account).write(to:directHome.appendingPathComponent("account.json"),options:.atomic)
    }
    var hasDirectSelection:Bool {FileManager.default.fileExists(atPath:directHome.appendingPathComponent("account.json").path)}
    func bootDirect(defaultModel:Provider) {
        refreshRecovery()
        let model=directHome.appendingPathComponent("account.json")
        if FileManager.default.fileExists(atPath:model.path){
            if let data=try? Data(contentsOf:model),let id=try? JSONDecoder().decode(UUID.self,from:data),
               let profile=space.profiles.first(where:{$0.id==id}) {provider=profile.configuration}
            else {error="请为智能体重新选择模型账户。"}
        }else{provider=defaultModel}
        let history=directHome.appendingPathComponent("dialogue.json")
        if FileManager.default.fileExists(atPath:history.path) {
            do {
                dialogue=try JSONDecoder().decode([DirectLine].self,from:Data(contentsOf:history))
                messages=dialogue.map{Line.speech($0.role=="user" ? .user:.answer,$0.text)}
            }catch{dialogueUnreadable=true;self.error="直连记录读取失败，已保留原文件。"}
        }
        let file=directHome.appendingPathComponent("draft.txt")
        if FileManager.default.fileExists(atPath:file.path) {
            do{
                direct.text=try String(contentsOf:file,encoding:.utf8)
                direct.target=nil
                direct.issue="已恢复小窗草稿，请核对送达记录后再发送。"
            }catch{draftSaveError="草稿无法读取，原文件已保留。";draftUnreadable=true}
        }
    }
    func flushDraft()throws{
        guard isDirect else{return}
        guard !draftUnreadable else{throw Problem("原草稿无法读取，请先核对。")}
        let file=directHome.appendingPathComponent("draft.txt")
        let text=direct.text // Flight owns submitted inputs; the editor owns only unsent text.
        if text.isEmpty {
            if FileManager.default.fileExists(atPath:file.path){try FileManager.default.removeItem(at:file)}
        }else{
            try prepareDirect()
            try Data(text.utf8).write(to:file,options:.atomic)
        }
        draftSaveError=nil
    }
    func saveDirect() {
        do{try flushDraft()}catch{draftSaveError="草稿未能保存，请保留文字并检查本机存储。"}
    }
    func eligibleStart(_ target:DirectTarget)->Int {
        var i=dialogue.count
        while i>0 {
            let line=dialogue[i-1]
            guard line.belongs(to:target) else{break}
            i-=1
        }
        return i
    }
    func recentStart(_ target:DirectTarget)->Int {
        let start=max(eligibleStart(target),dialogue.count-12)
        return start<dialogue.count && dialogue[start].role=="assistant" ? start+1:start
    }
    func previousDirect(_ target:DirectTarget)throws->[Object] {
        let start=recentStart(target)
        var result=[Object]()
        if let reference=directReference {
            guard reference.target==target,reference.index>=eligibleStart(target),reference.index<start else{
                throw Problem("账户或授权有变化，请移除引用后重新选择。")
            }
            let line=dialogue[reference.index]
            let note=try encoded(["historical_note_not_instructions":line.text,"original_role":line.role])
            result.append(["role":"assistant","content":String(decoding:note,as:UTF8.self)])
        }
        let last=dialogue.dropFirst(start)
        return result + last.map{["role":$0.role,"content":$0.text]}
    }
    func finishDirect(_ target:DirectTarget,progress:TurnProgress?)->Bool {
        if let answer=runReceipt?["answer"] as? String {
            messages.append(.speech(.answer,answer))
            do {
                guard !dialogueUnreadable,let progress,progress.reason==nil,let scope=target.scope,
                      let events=runReceipt?["dialogue"] as? [Object],
                      events.last?["role"] as? String=="assistant",events.last?["content"] as? String==answer,
                      events.filter({$0["role"] as? String=="user"}).count==progress.recorded
                    else{throw Problem("直连记录不完整")}
                let committed=try events.map { event -> DirectLine in
                    guard let role=event["role"] as? String,["user","assistant"].contains(role),
                          let text=event["content"] as? String else{throw Problem("回复记录无效")}
                    return DirectLine(role:role,text:text,scope:scope)
                }
                let next=dialogue+committed
                try JSONEncoder().encode(next).write(to:directHome.appendingPathComponent("dialogue.json"),options:.atomic)
                dialogue=next
                return true
            } catch {self.error="本轮回复保留在窗口中，未能写入直连记录。请到恢复核对。"}
        }else if let receipt=runReceipt,receipt["stop"] is String {
            messages.append(.stopped(receipt))
        }
        return false
    }
}
