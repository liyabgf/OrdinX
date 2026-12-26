import Foundation
import SwiftUI

// An owner keeps an independent copy, with a stable identity across edits.
// No links to the chat database are needed to open the copy.
struct Kept: Codable, Identifiable, Equatable {
    enum Kind:String,Codable,CaseIterable {
        case text="文字",page="交互页",decision="决定"
        var icon:String {
            switch self {case .text:return "doc.text";case .page:return "rectangle.on.rectangle";case .decision:return "pin"}
        }
    }
    var id=UUID()
    var revision=0
    var date=Date()
    var kind:Kind
    var title:String
    var body:String
    var origin:String
    var pageState:String?
    var program:String?=nil
    var creator:Recipient?=nil
    var joint:ProjectScope?=nil
    var retired=false
    var address:String { id.uuidString+"@"+String(revision) }
    var label:String {title+" · 第 "+String(revision)+" 版"}

}

struct Shelf {
    let folder:URL
    private var fm:FileManager{.default}
    func all()throws->[Kept] {
        guard fm.fileExists(atPath:folder.path) else{return []}
        return try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isRegularFileKey],options:.skipsHiddenFiles)
            .filter{$0.pathExtension=="json"}
            .map { file in
                let entry=try JSONDecoder().decode(Kept.self,from:Data(contentsOf:file))
                guard file.deletingPathExtension().lastPathComponent==entry.address else{throw Problem("个人空间版本与文件名不符")}
                return entry
            }.sorted{$0.date>$1.date}
    }
    func heads()throws->[Kept]{
        let versions=try all()
        return Dictionary(grouping:versions,by:\.id).compactMap{$0.value.max{$0.revision<$1.revision}}.sorted{$0.date>$1.date}
    }
    @discardableResult
    func save(_ source:Kept)throws->Kept {
        var item=source
        item.title=item.title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !item.title.isEmpty,!item.body.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{
            throw Problem("请填写名称和内容")
        }
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let head=try heads().first{$0.id==source.id}
        guard (head?.revision ?? 0)==source.revision else{throw Problem("已有新版本，请重新打开后再修改")}
        item.revision+=1
        item.date=Date()
        let data=try JSONEncoder().encode(item)
        let staged=folder.appendingPathComponent("."+UUID().uuidString)
        try data.write(to:staged,options:.withoutOverwriting)
        defer{try? fm.removeItem(at:staged)}
        // An atomic no-clobber publication also protects concurrent windows.
        try fm.linkItem(at:staged,to:folder.appendingPathComponent(item.address+".json"))
        return item
    }
    func newVersion(_ candidate:Kept,of previous:Kept)throws->Kept {
        guard candidate.kind==previous.kind, !previous.retired, candidate.kind != .decision else{
            throw Problem("请选择同类的有效作品")
        }
        var result=candidate
        result.id=previous.id
        result.revision=previous.revision
        result.title=previous.title
        return result
    }
    func resolve(_ selected:[Kept])throws->[Object]{
        if selected.isEmpty{return []}
        let current=try heads()
        return try selected.map{item in
            guard let head=current.first(where:{$0.address==item.address && !$0.retired}) else{
                throw Problem("「"+item.title+"」已改变或撤回，请移除旧引用后重新选择。")
            }
            // Host-only locations. Neither path enters the tool schema, log or reply.
            let successor=head.id.uuidString+"@"+String(head.revision+1)+".json"
            return ["id":head.address,"kind":head.kind.rawValue,"title":head.title,
                    "record":folder.appendingPathComponent(head.address+".json").path,
                    "successor":folder.appendingPathComponent(successor).path]
        }
    }
}

struct SavedShare:Identifiable {
    let item:Kept
    let model:String
    let endpoint:URL
    let account:UUID
    var id:UUID{item.id}
}

struct Activity:Identifiable {
    var id:URL
    let date:Date
    let place:Place
    let number:Int
    let state:String
    let title:String
    let recipient:String
    let offered:[String]
    let opened:[String]
    let changes:[String]
    let stop:String?
    var network:[String]=[]
    var reportedUsage:String?
    var metrics:String?
    var audit:String{[state,metrics,reportedUsage].compactMap{$0}.joined(separator:" · ")}
    static func load(_ places:[Place],job:ProjectJob=ProjectJob())throws->([Activity],[String]){
        var result=[Activity](),unavailable=[String]()
        for p in places{
            try job.check()
            let root=URL(fileURLWithPath:p.path,isDirectory:true)
            if let location=p.location,(try? AgentLocation(root)) != location {unavailable.append(p.title);continue}
            let folder=root.appendingPathComponent("versions",isDirectory:true)
            guard let dirs=try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) else{
                unavailable.append(p.title);continue
            }
            for dir in dirs{
                try job.check()
                guard let n=Int(dir.lastPathComponent),n>0 else{continue}
                do {
                    let request=try object(Data(contentsOf:dir.appendingPathComponent("request.json")))
                    let command=request["request"] as? Object ?? [:]
                    let receipt=(try? object(Data(contentsOf:dir.appendingPathComponent("receipt.json")))) ?? [:]
                    let status=receipt["state"] as? String ?? "missing"
                    let state=["review":"候选已保存","returned":"已返回","conversation":"已回复","stopped":"已停止","unsaved":"未保存","restored":"已恢复","edited":"手动保存"][status] ?? "结果未确认"
                    let target=command["recipient"] as? Object
                    let recipient=[target?["model"] as? String,target?["endpoint"] as? String].compactMap{$0}.joined(separator:" · ")
                    let titles=command["offered"] as? [Object] ?? []
                    let read=receipt["read_saved"] as? [String] ?? []
                    func label(_ entry:Object)->String{(entry["title"] as? String ?? "未命名")+" · v"+((entry["id"] as? String)?.split(separator:"@").last.map(String.init) ?? "?")}
                    let changes=receipt["changes"] as? [String:String] ?? [:]
                    let summary=command["goal"] as? String ?? command["edit"] as? String ?? state
                    result.append(Activity(id:dir,date:Date(timeIntervalSince1970:request["started_unix"] as? Double ?? 0),place:p,number:n,state:state,title:summary,recipient:recipient,offered:titles.map(label),opened:titles.filter{read.contains($0["id"] as? String ?? "")}.map(label),changes:changes.keys.sorted(),stop:receipt["stop"] as? String))
                    if let observed=receipt["observed"] as? Object,
                       let ms=observed["elapsed_ms"] as? Double,
                       let count=observed["tool_attempts"] as? Int,
                       let errors=observed["tool_errors"] as? Int,
                       let interrupted=observed["tool_interrupted"] as? Int{
                        result[result.count-1].metrics=String(format:"%.1f 秒",ms/1000)+" · 工具 "+String(count)+" 次，失败 "+String(errors)+" 次，中断 "+String(interrupted)+" 次"
                    }
                    if let usage=receipt["usage"] as? [Any],!usage.isEmpty{
                        let counts=usage.compactMap{($0 as? Object)?["total_tokens"] as? Int}.filter{$0>=0}
                        let sum=counts.reduce(0.0){$0+Double($1)}
                        let slots=(receipt["reviews"] as? [Object])?.count ?? 0
                        let label=slots==0 ? "模型回复 ":"模型调用（含 \(slots) 个助手预留，未必收到回复）"
                        result[result.count-1].reportedUsage=label+String(usage.count)+" 次，"+(counts.isEmpty ? "用量未知":"已报告 "+String(format:"%.0f",sum)+" tokens（"+String(counts.count)+" 次有记录）")
                    }
                    if command["web"] as? Bool==true{
                        try ProjectHistory.blocks(dir.appendingPathComponent("history.jsonl"),job:job){block in
                            guard let calls=block.first?["tool_calls"] as? [Object] else{return}
                            for (i,call) in calls.enumerated(){
                                guard let fn=call["function"] as? Object,fn["name"] as? String=="web",
                                      let raw=fn["arguments"] as? String,let args=try? object(Data(raw.utf8)) else{continue}
                                let op=args["op"] as? String ?? "web"
                                let text=block.count>i+1 ? block[i+1]["content"] as? String ?? "":""
                                let output=try? object(Data(text.utf8))
                                let web=output?["result"] as? Object
                                let site=web?["url"] as? String ?? args["url"] as? String ?? ""
                                let query=args["query"] as? String ?? ""
                                let status=(web?["status"] as? Int).map{String($0)} ?? (web==nil ? "未确认":"已返回")
                                result[result.count-1].network.append([op,query,site,status].filter{!$0.isEmpty}.joined(separator:" · "))
                            }
                        }
                    }
                }catch is CancellationError {throw CancellationError()}catch{unavailable.append(p.title+" · v"+String(n))}
            }
        }
        return (result.sorted{a,b in a.date==b.date ? a.number>b.number:a.date>b.date},unavailable)
    }
}

@MainActor extension Desk {
    var shelf:Shelf{Shelf(folder:storage.appendingPathComponent("Kept"))}
    func recordLine(_ line:Line,kind:Kept.Kind){
        let source=heading+" · "+line.who+(line.turn.map{" · v"+String($0)} ?? "")
        proposeSave(Kept(kind:kind,title:String(line.body.prefix(30)),body:line.body,origin:source))
    }
    func proposeSave(_ value:Kept){
        guard !temporary else{error="临时聊天不写入个人收藏";return}
        attempt{
            saveTargets=try shelf.heads().filter{!$0.retired && $0.kind==value.kind && value.kind != .decision}
            saving=value
        }
    }
    func queue(_ item:Kept)throws{
        guard !locked,!temporary else{throw Problem("请在空闲的普通对话中选择。")}
        try resolveAccount()
        let endpoint=try provider.validate()
        _=try shelf.resolve([item])
        shares.removeAll{$0.id==item.id}
        shares.append(SavedShare(item:item,model:provider.modelID,endpoint:endpoint,account:provider.account))
    }
    func sharedMaterial()throws->[Object]{
        guard !shares.isEmpty else{return []}
        try resolveAccount()
        let endpoint=try provider.validate()
        guard !temporary,shares.allSatisfy({$0.endpoint==endpoint && $0.model==provider.modelID && $0.account==provider.account}) else{
            throw Problem("模型或接口已切换，请移除之前选的材料并重新确认。")
        }
        return try shelf.resolve(shares.map(\.item))
    }
    func useSavedSelection(_ entry:Kept, value:String)throws{
        guard !temporary,!locked else{throw Problem("请回到空闲的普通对话")}
        _=try shelf.resolve([entry])
        citation=Excerpt(name:entry.title,version:entry.revision,text:value,offset:0,kind:"收藏页选择",kept:entry.address)
        scheduleRemember()
    }
}
