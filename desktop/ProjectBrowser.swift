import Foundation

// A per-channel cursor. Only the current page's destinations survive. The
// independent composer offer is neither consumed nor advanced by looking.
struct ProjectBrowser:Sendable {
    enum Step:Sendable {
        case versions(Int), drafts(Int), resume(String)
        case compare(Int,Int,Int) // version, list, offset
        case difference(Int,Int,Int) // version, list, row
        case directory(Int,String,Int,Int) // version, relative folder, offset, version list offset
        case file(Int,String,Int,Int,Int,[Int],String?) // version, name, directory/list offsets, byte, prior offsets, stamp
    }
    var session:DraftSession?
    private var comparison:ReviewIndex?
    private(set) var proposal:ReviewProposal?
    let root=UUID()
    private var routes=[UUID:Step]()
    private mutating func issue(_ step:Step)->UUID {
        let key=UUID();routes[key]=step;return key
    }
    private static let size=24
    private mutating func range(_ start:Int,_ total:Int,_ page:inout BrowsePage,_ make:(Int)->Step)throws->Range<Int> {
        guard start==0 || start<total else{throw Problem("目录已改变")}
        if start>0 {page.previous=issue(make(start-Self.size))}
        let end=min(start+Self.size,total)
        if end<total {page.next=issue(make(end))}
        page.note=total==0 ? "这里没有文件":"\(start+1)–\(end) / \(total)"
        return start..<end
    }
    private static func label(_ name:String)->String {
        name.utf8.count<=640 ? name:"…"+String(decoding:name.utf8.suffix(640),as:UTF8.self)
    }
    private static func kind(_ v:Version)->String {
        if v.state=="conversation" {return "v\(v.id) · 对话"}
        return v.title
    }
    private mutating func render(_ key:UUID,_ versions:[Version],_ base:Int,_ folder:LiveFolder,_ store:FileDrafts,_ job:ProjectJob)throws->BrowsePage {
        guard let step=key==root ? Step.versions(0):routes[key] else{throw Problem("请重新打开")}
        routes.removeAll();proposal=nil;session=nil
        func version(_ n:Int)throws->Version {
            let i=versions.count-1-n
            guard versions.indices.contains(i),versions[i].id==n,versions[i].files.lastPathComponent=="files" else{throw Problem("没有快照")}
            return versions[i]
        }
        switch step {
        case let .drafts(start):
            var p=BrowsePage(title:"本机文件草稿 · 最近编辑优先")
            p.back=issue(.versions(0))
            let names=try store.names()
            for i in try range(start,names.count,&p,Step.drafts){
                if let r=try? store.entry(names[i]) {
                    p.rows.append(.init(id:issue(.resume(r.name)),title:r.name,detail:"基于 v\(r.base)"+(r.base==base ? "":" · 需核对"),available:true))
                }else{p.rows.append(.init(id:UUID(),title:"无法读取的草稿",detail:"未覆盖",available:false))}
            }
            return p
        case let .resume(name):
            var p=BrowsePage(title:name)
            p.back=issue(.drafts(0))
            try prepare(&p,name,folder,store,base,nil,job)
            return p
        case let .compare(n,list,start):
            let v=try version(n)
            if comparison?.number != n {
                comparison=try ReviewIndex(folder,base,n,versions.first!.id,job)
            }
            guard let index=comparison else{throw Problem("无法对照")}
            var p=BrowsePage(title:"当前稿 v\(base) → \(Self.kind(v)) · \(index.summary)")
            p.back=issue(.directory(n,"",0,list))
            for i in try range(start,index.rows.count,&p,{.compare(n,list,$0)}) {
                let row=index.rows[i]
                p.rows.append(.init(id:issue(.difference(n,list,i)),title:Self.label(row[0]),detail:index.label(i),available:true))
            }
            if index.rows.isEmpty {p.note="没有差异"}
            else if (n>base && v.isCandidate && v.parent==base) || (n<base && ["imported","edited","restored","returned"].contains(v.state)) {
                proposal=ReviewProposal(source:.snapshot(index,n>base))
                p.action=proposal?.offer
            }else{p.note+=" · 仅对照"}
            return p
        case let .difference(n,list,i):
            guard let index=comparison,index.number==n else{throw Problem("请重新对照")}
            var p=BrowsePage(title:"v\(base) → v\(n) · \(index.label(i)) · \(Self.label(index.rows[i][0]))")
            p.back=issue(.compare(n,list,i/Self.size*Self.size))
            p.text=index.diff(folder,base,i)
            p.note="− 当前稿　＋ 所选版"
            if i>0 {p.previous=issue(.difference(n,list,i-1))}
            if i+1<index.rows.count {p.next=issue(.difference(n,list,i+1))}
            return p
        case .versions(let start):
            comparison=nil
            var p=BrowsePage(title:"版本 · 当前稿 v\(base)")
            p.drafts=issue(.drafts(0))
            p.current=issue(.directory(base,"",0,start))
            if let candidate=versions.first(where:{$0.id>base && $0.isCandidate && $0.files.lastPathComponent=="files"}) {
                p.candidate=issue(.directory(candidate.id,"",0,start))
            }
            for i in try range(start,versions.count,&p,Step.versions) {
                let v=versions[i]
                let available=v.files.lastPathComponent=="files" && ["imported","edited","returned","restored","review","stopped","conversation"].contains(v.state)
                let id=available ? issue(.directory(v.id,"",0,start)):UUID()
                var detail=v.id==base ? "当前稿":v.id==0 ? "原件":"基于 v\(v.inputVersion)"
                if let receipt=v.ownerReceipt {detail+=" · "+receipt.message}
                if !available {detail+=" · 无可读快照"}
                p.rows.append(.init(id:id,title:Self.kind(v),detail:detail,available:available))
            }
            return p
        case let .directory(n,path,start,list):
            comparison=nil
            let v=try version(n)
            let dir="versions/\(n)/files"+(path.isEmpty ? "":"/"+path)
            let listing=try folder.read(dir,listing:true,offset:0,entryLimit:20000)
            guard let names=listing["entries"] as? [String] else{throw Problem("无法读取")}
            var p=BrowsePage(title:Self.kind(v)+" / "+Self.label(path))
            if n != base && path.isEmpty {p.compare=issue(.compare(n,list,0))}
            p.back=issue(path.isEmpty ? .versions(list):.directory(n,(path as NSString).deletingLastPathComponent,0,list))
            // Old receipts are lazy. Do not load their unbounded answer or
            // journal just to annotate the file list.
            var entries=names
            let prefix=path.isEmpty ? "":path+"/"
            if !v.deferredChanges {
                for (name,state) in v.changes where state=="removed" && name.hasPrefix(prefix) {
                    try job.check()
                    let leaf=String(name.dropFirst(prefix.count))
                    if !leaf.contains("/") {entries.append(leaf)}
                    if entries.count>20000 {throw Problem("目录过大")}
                }
            }
            func order(_ name:String)->Int {v.changes[prefix+name]==nil ? 1:0}
            entries.sort{order($0)==order($1) ? $0<$1:order($0)<order($1)}
            for i in try range(start,entries.count,&p,{.directory(n,path,$0,list)}) {
                let leaf=entries[i],name=prefix+leaf
                let directory=leaf.hasSuffix("/")
                let change=v.changes[name] ?? ""
                let available=change != "removed" && name.utf8.count<=4096
                let route:Step=directory ? .directory(n,String(name.dropLast()),0,list):.file(n,name,start,list,0,[],nil)
                let detail=directory ? "文件夹":["added":"新增","modified":"修改","removed":"已移除"][change] ?? "文件"
                p.rows.append(.init(id:available ? issue(route):UUID(),title:Self.label(leaf),detail:detail,available:available))
            }
            if v.deferredChanges {p.note+=" · 旧版未标注变动"}
            return p
        case let .file(n,name,start,list,offset,history,stamp):
            let v=try version(n)
            var p=BrowsePage(title:Self.kind(v)+" / "+Self.label(name))
            p.back=issue(.directory(n,(name as NSString).deletingLastPathComponent,start,list))
            guard let data=try? folder.read("versions/\(n)/files/"+name,listing:false,offset:offset),
                  let value=data["text"] as? String,let bytes=data["bytes"] as? Int64,
                  let tag=data["version"] as? String,stamp==nil || tag==stamp,!value.utf8.contains(0) else{
                p.note="非 UTF-8 文本、文件已变化或不可读取。"
                return p
            }
            p.text=value
            p.note=bytes==0 ? "空文件":"字节 \(offset+1)–\(offset+value.utf8.count) / \(bytes)"
            if n==base && offset==0 && bytes<=DraftBody.limit && name.utf8.count<=640 {
                do {try prepare(&p,name,folder,store,base,tag,job)}
                catch {p.note="无法核对本机草稿 · 仅预览"}
            }
            if let last=history.last {p.previous=issue(.file(n,name,start,list,last,Array(history.dropLast()),tag))}
            if let next=data["next"] as? Int {
                if history.count<255 {p.next=issue(.file(n,name,start,list,next,history+[offset],tag))}
                else {p.note+=" · 已到预览上限"}
            }
            return p
        }
    }
    // Editing must never start from a preview fragment. Revalidate the file
    // stamp across the UTF-8 page boundaries. A deleted file still has a draft.
    private mutating func prepare(_ p:inout BrowsePage,_ name:String,_ folder:LiveFolder,_ store:FileDrafts,_ base:Int,_ stamp:String?,_ job:ProjectJob)throws {
        let record=try store.read(name)
        func complete()throws->String? {
            var tag=stamp,text=""
            while true {
                try job.check()
                let data=try folder.read("versions/\(base)/files/"+name,listing:false,offset:text.utf8.count)
                guard let chunk=data["text"] as? String,!chunk.utf8.contains(0),let bytes=data["bytes"] as? Int64,bytes<=DraftBody.limit,
                      let current=data["version"] as? String,tag==nil || tag==current else{return nil}
                tag=current;text+=chunk
                if text.utf8.count==bytes{return text}
                guard !chunk.isEmpty,text.utf8.count<bytes else{return nil}
            }
        }
        let live=try? complete()
        guard let original=record?.original ?? live else{return}
        let state=DraftSession(store:store,name:name,base:record?.base ?? base,original:original,revision:record?.revision)
        session=state
        let conflict=state.base != base || live.map{original.utf8.elementsEqual($0.utf8)} != true
        p.draft=DraftPage(ticket:state.ticket,revision:state.revision,base:state.base,current:base,body:record?.body ?? DraftBody(text:original),conflict:conflict,live:live)
        if let live {
            proposal=ReviewProposal(source:.file(name,live))
            p.action=proposal?.offer
        }
    }
    func read(_ key:UUID,_ binding:ProjectBinding,_ store:FileDrafts,_ versions:[Version],_ base:Int,_ job:ProjectJob)throws->(Self,BrowsePage) {
        try binding.checked(job){
            var state=self
            let folder=try LiveFolder(binding.location.url)
            let page=try state.render(key,versions,base,folder,store,job)
            let status=try Core.call(["status",binding.root.path],reading:job)
            guard status["latest"] as? Int==versions.first?.id,status["base"] as? Int==base else{throw Problem("版本已改变")}
            return (state,page)
        }
    }
}
