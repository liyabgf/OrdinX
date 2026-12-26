import Foundation
import ImageIO

// Both adapters consume the same values. Never pass a Desk, NSImage,
// TextSelection or untyped Foundation JSON graph to a worker.
struct ProjectDocument:Sendable {
    let name:String
    var contents="",binary=false,preview=false
    var picture:Data?
    var previous:String?
    private var failed=false
    // A missing/unreadable last file should not prevent opening the whole
    // project. Explicit browsing and post-commit refresh must fail closed.
    func checkRead()throws {
        if failed {throw Problem("文件读取失败，请检查项目及访问权限。")}
    }
    init(_ name:String,version:Version?,versions:[Version]){
        self.name=name
        guard !name.isEmpty,let version else{return}
        let url=version.files.appendingPathComponent(name,isDirectory:false)
        guard let bytes=try? Data(contentsOf:url) else{binary=true;failed=true;return}
        guard !bytes.contains(0),let value=String(data:bytes,encoding:.utf8) else{
            binary=true
            if let source=CGImageSourceCreateWithData(bytes as CFData,nil),CGImageSourceGetCount(source)>0 {
                picture=bytes
            }
            return
        }
        contents=value
        preview=["html","htm"].contains(url.pathExtension.lowercased())
        if version.id>0,let parent=versions.first(where:{$0.id==version.parent}),parent.regular(name){
            previous=try? String(contentsOf:parent.files.appendingPathComponent(name),encoding:.utf8)
        }
    }
}

struct ProjectSelection:Sendable {
    let number:Int
    let files:[String]
    let fileIndex:Set<String>
    let document:ProjectDocument
    let pages:[String]
    let details:Version?
    init(number:Int,files:[String],document:ProjectDocument,details:Version?=nil){
        self.details=details;fileIndex=Set(files)
        self.number=number;self.files=files;self.document=document
        pages=files.filter{["htm","html"].contains(($0 as NSString).pathExtension.lowercased())}
    }
    static func read(_ v:Version,in versions:[Version],filename:String,preferFile:Bool,job:ProjectJob)throws->Self {
        let item=try v.detailed(job)
        let fm=FileManager.default
        var names=[String]()
        func collect(_ dir:URL,_ prefix:String)throws{
            let keys:Set<URLResourceKey>=[.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey]
            for entry in try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:Array(keys)){
                try job.check()
                let attrs=try entry.resourceValues(forKeys:keys)
                if attrs.isSymbolicLink==true {continue}
                let name=prefix+entry.lastPathComponent
                if attrs.isDirectory==true {try collect(entry,name+"/")}
                else if attrs.isRegularFile==true {names.append(name)}
            }
        }
        if fm.fileExists(atPath:v.files.path){try collect(v.files,"")}
        let files=names.sorted()
        let changed=files.filter{item.changes[$0] != nil}
        let added=changed.filter{item.changes[$0]=="added"}
        let preferred=added.count==1 ? added.first : (changed.count==1 ? changed.first:nil)
        try job.check()
        let existing=files.contains(filename) ? filename:nil
        let name=(preferFile ? existing:nil) ?? preferred ?? existing ?? files.first ?? ""
        return Self(number:v.id,files:files,document:ProjectDocument(name,version:item,versions:versions),details:v.deferredChanges ? item:nil)
    }
}

extension Version {
    fileprivate mutating func indexChanges(_ job:ProjectJob)throws {
        changeNames=changes.keys.sorted()
        guard isCandidate else{return}
        let changed=try changeNames.filter {name in
            try job.check()
            return changes[name] != "removed" && regular(name)
        }
        changedFiles=changed
        pages=changed.filter{["html","htm"].contains(($0 as NSString).pathExtension.lowercased())}
        documents=changed.filter{["md","txt","csv"].contains(($0 as NSString).pathExtension.lowercased())}
    }
    func detailed(_ job:ProjectJob)throws->Version {
        guard deferredChanges else{return self}
        try job.check()
        let dir=files.deletingLastPathComponent()
        let receipt=try object(Data(contentsOf:dir.appendingPathComponent("receipt.json")))
        guard receipt["state"] as? String==state,let changes=receipt["changes"] as? [String:String] else{
            throw Problem("版本记录已改变，请核对项目。")
        }
        var item=self
        item.changes=changes;item.deferredChanges=false
        if let request=try? object(Data(contentsOf:dir.appendingPathComponent("request.json"))) {
            item.goal=(request["request"] as? Object)?["goal"] as? String
        }
        try item.indexChanges(job)
        return item
    }
}

struct ProjectRead:Sendable {
    let url:URL
    let expected:AgentLocation?
    var showAccess=true
    var saved:Place?
    var selected:Int?
    var filename=""
    var acceptedOnly=false
    func read(_ job:ProjectJob) throws->ProjectSnapshot {
        dispatchPrecondition(condition:.notOnQueue(.main))
        return try snapshot(job)
    }
    func snapshot(_ job:ProjectJob=ProjectJob())throws->ProjectSnapshot {
        let location=try AgentLocation(url)
        if let expected,expected != location {throw Problem("项目已替换，请重新打开。") }
        let status=try Core.call(["status",url.path],reading:job)
        let loaded=try AgentLocation(url)
        guard loaded==location else{throw Problem("项目已切换") }
        let links=try Core.call(["peers",url.path],reading:job)
        guard let latest=status["latest"] as? Int,let head=status["base"] as? Int,latest>=0,head>=0,head<=latest else{throw Problem("未识别项目版本")}
        let historyStart=max(0,latest-(ProjectHistory.size-1))
        var list=[Version]()
        var takeover:Int?
        for n in 0...latest{
            try job.check()
            // Large receipts may contain the complete answer. Do not let
            // temporary Foundation JSON graphs survive the catalogue scan.
            try autoreleasepool {
                let folder=url.appendingPathComponent("versions/\(n)")
                func record(_ name:String)->Object{
                    (try? object(Data(contentsOf:folder.appendingPathComponent(name)))) ?? [:]
                }
                let request=record("request.json")
                let receipt=record("receipt.json")
                let command=request["request"] as? Object
                let target=command?["recipient"] as? Object
                let state=receipt["state"] as? String ?? "interrupted"
                let dir=folder.appendingPathComponent("files")
                list.append(Version(id:n,state:state,files:FileManager.default.fileExists(atPath:dir.path) ? dir:folder.appendingPathComponent("draft"),parent:receipt["base"] as? Int ?? request["base"] as? Int ?? 0, changes:receipt["changes"] as? [String:String] ?? [:],
                    settlementData:saved?.pending?.version==n ? try? encoded(receipt.filter{["state","progress","version","run_id","answer"].contains($0.key)}):nil,
                    source:request["base"] as? Int,scope:ConversationScope.read(target),goal:command?["goal"] as? String))
                if let action=receipt["owner_action"] as? Object,let raw=action["id"] as? String,let id=UUID(uuidString:raw),
                   let op=action["op"] as? String,let base=action["base"] as? Int,base>=0,base<n,
                   (state=="edited" && op=="edit") || (state=="restored" && ["adopt","restore"].contains(op) && receipt["from"] is Int) {
                    let from=receipt["from"] as? Int ?? base
                    let label=op=="edit" ? "编辑":op=="adopt" ? "采用":"恢复"
                    list[n].adopted=op=="adopt"
                    let message="已\(label) v\(from) → v\(n) · 回执 \(id.uuidString.prefix(8))"
                    list[n].ownerReceipt=ReviewResult(ticket:id,message:message,committed:n)
                }
                // The version picker needs identity, lineage and state, not the
                // full change map of every earlier snapshot. Don't stat its files.
                if n<historyStart {list[n].goal=list[n].goal.map{String($0.prefix(30))}}
                if n<historyStart && !list[n].changes.isEmpty {
                    list[n].changes=[:];list[n].deferredChanges=true
                }else{try list[n].indexChanges(job)}
                if n==latest,receipt["base"] as? Int==head,TurnProgress.wasCancelled(receipt) {
                    takeover=n
                }
                if state=="conversation",n==latest,receipt["automatic"] as? Bool != true,
                   let from=receipt["continued_from"] as? Int,receipt["base"] as? Int==head,
                   list.contains(where:{$0.id==from && $0.parent==head && $0.isCandidate}) {
                    takeover=from
                }
                if state=="review",n==latest,receipt["continued_from"] is Int,
                   receipt["automatic"] as? Bool != true,receipt["base"] as? Int==head {takeover=n}
            }
        }
        // An older live candidate is also an input choice, even when its
        // journal page has not been fetched yet.
        if let index=list.lastIndex(where:{$0.id>head && $0.isCandidate}),list[index].deferredChanges {
            list[index]=try list[index].detailed(job)
        }
        let versions=Array(list.reversed())
        let saved=saved.flatMap{$0.base==head && versions.indices.contains($0.version) ? $0:nil}
        let history=try ProjectHistory.read(url,versions:list[historyStart...],showAccess:showAccess,job:job)
        let choice=acceptedOnly ? head:(selected ?? saved?.version ?? takeover ?? head)
        guard let v=versions.first(where:{$0.id==choice}) else{throw Problem("未找到项目版本")}
        let selection=try ProjectSelection.read(v,in:versions,filename:saved?.file ?? filename,
                                                preferFile:saved != nil || selected != nil,job:job)
        try job.check()
        let snapshot=ProjectSnapshot(url:url,location:loaded,head:head,versions:versions,history:history,historyStart:historyStart,
                                     peers:try encoded(links),takeover:takeover,selection:selection)
        try snapshot.checkVersion(job)
        return snapshot
    }
}

struct ProjectSnapshot:Sendable {
    let url:URL
    let location:AgentLocation
    let head:Int
    let versions:[Version]
    let history:[Line]
    let historyStart:Int
    let peers:Data
    let takeover:Int?
    let selection:ProjectSelection

    // Check again after any potentially slow staging step. The actual
    // edit/send still uses the core's binding check under the project lock.
    func checkVersion(_ job:ProjectJob)throws {
        try job.check()
        let status=try Core.call(["status",url.path],reading:job)
        guard try AgentLocation(url)==location,status["base"] as? Int==head,
              status["latest"] as? Int==versions.first?.id else{
            throw Problem("读取期间项目有变化，请重新打开。")
        }
    }
}

extension Line {
    static func resultLine(_ content:String,version:Int)->Line {
        let output=try? object(Data(content.utf8))
        let result=output?["result"] as? Object
        var title="操作结果"
        if output?["error"] != nil {title="操作失败"}
        if let state=output?["state"] as? String {title=state=="not_started" ? "未执行":"已中断"}
        if result?["timed_out"] as? Bool==true {title="执行超时"}
        else if let ok=result?["success"] as? Bool {
            title=ok ? "执行成功":"执行失败"
            if let code=result?["exit"] as? Int { title+=" · \(code)" }
        }
        let http=result?["status"] as? Int
        if let http,http>=400 {title="请求失败 · HTTP "+String(http)}
        var line=Line("结果",title)
        line.unsuccessful=output?["error"] != nil || output?["state"] != nil || result?["success"] as? Bool==false || result?["timed_out"] as? Bool==true || (http ?? 0)>=400
        line.detail=content
        if let id=result?["output"] as? Int,id>=0,let bytes=result?["bytes"] as? Int,bytes>=0 {
            if bytes==0 {line.detail="无输出"}
            else if let text=result?["text"] as? String,text.utf8.count==bytes,result?["offset"] as? Int==0 {line.detail=text}
            else {
                line.output=ProjectOutput(version:version,id:id,bytes:bytes)
            }
        }
        return line
    }

    static func actions(_ calls:[Object])->[Line] {
        calls.map{call in
            let args=call["arguments"] as? String ?? ""
            let info=try? object(Data(args.utf8))
            return Line("操作",info?["command"] as? String ?? "\(call["name"] ?? "")  \(args)")
        }
    }
    static func accessNotice(_ content:String,turn:Int,recipient:Recipient?,permission:UUID?)->Line? {
        guard let output=try? object(Data(content.utf8)),
              let result=output["result"] as? Object,result["granted"] as? Bool==false,
              let reason=result["access_request"] as? String,!reason.isEmpty else{return nil}
        var line=Line("权限申请 · v"+String(turn),reason)
        line.turn=turn
        line.accessReason=reason
        line.accessTarget=recipient
        line.accessGeneration=permission
        return line
    }
}

// A preview is never bound to the editor. Page boundaries are byte offsets
// rounded down to UTF-8 scalar boundaries, including at a page transition.
struct ProjectTextPage:Sendable {
    static let automaticLayout=1_048_576
    static let width=16_384
    let number:Int
    let count:Int
    let text:String
    init(_ source:String,number:Int){
        let bytes=source.utf8
        let total=max(1,(bytes.count+Self.width-1)/Self.width)
        let page=min(total-1,max(0,number))
        func boundary(_ index:Int)->String.UTF8View.Index {
            var i=bytes.index(bytes.startIndex,offsetBy:min(index,bytes.count))
            while i != bytes.startIndex && i != bytes.endIndex && bytes[i] & 0xc0 == 0x80 {bytes.formIndex(before:&i)}
            return i
        }
        let start=boundary(page*Self.width),end=boundary((page+1)*Self.width)
        self.number=page;count=total;text=String(decoding:bytes[start..<end],as:UTF8.self)
    }
}

// Only the normalized bytes cross back to the composer. No AppKit objects
// or filesystem access during view layout.
enum ProjectImage {
    static func png(_ bytes:Data)throws->Data {
        let result=NSMutableData()
        guard let source=CGImageSourceCreateWithData(bytes as CFData,nil),
              let image=CGImageSourceCreateImageAtIndex(source,0,nil),
              let dest=CGImageDestinationCreateWithData(result,"public.png" as CFString,1,nil) else{throw Problem("无法读取这张图片。")}
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest) else{throw Problem("无法准备这张图片。")}
        return result as Data
    }
}
