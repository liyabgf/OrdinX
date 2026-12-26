import Foundation

// Value-only requests. A Desk owns presentation and request lifetime, not
// filesystem traversal. The host resolves review tickets to mutation verbs and paths.
struct ProjectBinding:Sendable {
    let root:URL
    let location:AgentLocation
    func checked<T>(_ job:ProjectJob,_ body:()throws->T)throws->T {
        func validate()throws {
            try job.check()
            guard try AgentLocation(root)==location else{throw Problem("项目目录已改变，请重新打开。")}
        }
        try validate()
        let result=try body()
        try validate()
        return result
    }
    func appending(_ source:Excerpt,to old:Version,job:ProjectJob)throws->String {
        try checked(job){
            let file=old.files.appendingPathComponent(source.name)
            let prior:String
            if FileManager.default.fileExists(atPath:file.path){
                guard old.regular(source.name) else{throw Problem("无法核对原文件，未取用。")}
                prior=try String(contentsOf:file,encoding:.utf8)
            }else{prior=""}
            return prior+(prior.isEmpty || prior.hasSuffix("\n") ? "":"\n")+source.text
        }
    }
    func read(_ output:ProjectOutput,at offset:Int,job:ProjectJob)throws->Data {
        try checked(job){
            guard output.version>=0,output.id>=0 else{throw Problem("原输出编号无效。")}
            let path="/versions/\(output.version)/output/\(output.id)"
            let url=root.appendingPathComponent(String(path.dropFirst()),isDirectory:false)
            guard url.resolvingSymlinksInPath().path==location.path+path else{throw Problem("原输出位置已改变。")}
            return try output.chunk(from:url,at:offset)
        }
    }
    func export(_ version:Version,name:String,buffer:String?,to url:URL)async throws {
        try await ProjectIO.commit {
            let fm=FileManager.default
            guard try AgentLocation(root)==location,version.regular(name),!fm.fileExists(atPath:url.path),
                  !url.deletingLastPathComponent().resolvingSymlinksInPath().path.appending("/").hasPrefix(location.path+"/") else{
                throw Problem("请核对原文件，并在项目外选择一个新文件名")
            }
            if let buffer {try Data(buffer.utf8).write(to:url,options:.withoutOverwriting)}
            else {try fm.copyItem(at:version.files.appendingPathComponent(name),to:url)}
        }
    }
    func document(_ version:Version,name:String,job:ProjectJob)throws->ProjectDocument {
        try checked(job){
            guard version.changedFiles.contains(name) else{throw Problem("候选文件已改变。")}
            return try version.document(name,in:[])
        }
    }
}

extension Version {
    func regular(_ name:String)->Bool {
        let url=files.appendingPathComponent(name,isDirectory:false)
        guard !name.isEmpty,!name.hasPrefix("/"),!name.split(separator:"/").contains(".."),
              url.resolvingSymlinksInPath().path.hasPrefix(files.resolvingSymlinksInPath().path+"/"),
              let attrs=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else{return false}
        return attrs.isRegularFile==true && attrs.isSymbolicLink != true
    }
    func workspacePage(_ name:String)throws->String {
        guard regular(name) else{throw Problem("工作空间文件不可用")}
        let content=try String(contentsOf:files.appendingPathComponent(name),encoding:.utf8)
        guard !content.isEmpty else{throw Problem("工作空间页面为空")}
        return content
    }
    func document(_ name:String,in versions:[Version])throws->ProjectDocument {
        guard regular(name) else{throw Problem("文件不可用，请重新核对版本。")}
        let value=ProjectDocument(name,version:self,versions:versions)
        try value.checkRead()
        return value
    }
}

struct ProjectBrowse:Sendable {
    let binding:ProjectBinding
    let version:Version
    let versions:[Version]
    let current:String
    let name:String?
    let known:[String]?
    func read(_ job:ProjectJob)throws->ProjectSelection {
        try binding.checked(job){
            if let known,let name {
                guard known.contains(name) else{throw Problem("此文件不在所选版本中。")}
                return ProjectSelection(number:version.id,files:known,document:try version.document(name,in:versions))
            }
            let value=try ProjectSelection.read(version,in:versions,filename:name ?? current,preferFile:name != nil,job:job)
            try value.document.checkRead()
            if let name,value.document.name != name {throw Problem("此版本中找不到原文件。")}
            return value
        }
    }
}

enum ProjectMutation:Sendable {
    case save(String,String,Excerpt?)
    case create(String,String)
    case add(URL,String,Bool,attachment:Bool)
    case restore(Int,adopt:Bool)
    var focus:String? {
        switch self {
        case .save(let name,_,_),.create(let name,_),.add(_,let name,_,_):return name
        case .restore:return nil
        }
    }
    var saving:Bool {if case .save=self{return true};return false}
    func form(base:Version)throws->Object {
        switch self {
        case let .save(name,text,source):
            let exists=FileManager.default.fileExists(atPath:base.files.appendingPathComponent(name).path)
            var result:Object=["op":exists ? "edit":"create","name":name,"text":text]
            if let source,text.contains(source.text){result["excerpt"]=try source.payload()}
            return result
        case let .create(name,text):return ["op":"create","name":name,"text":text]
        case let .add(url,name,replace,_):return ["op":replace ? "replace-file":"add","name":name,"source":url.path]
        case let .restore(number,adopt):return ["op":adopt ? "adopt":"restore","from":number]
        }
    }
}

struct ProjectCommit:Sendable {
    let binding:ProjectBinding
    let base:Version
    let latest:Int?
    let operation:ProjectMutation
    var review:ReviewProposal?
    // Once accepted, the caller must wait for the actual receipt, even if a
    // view disappears. Cancellation is only for speculative reads.
    func perform()async throws->Int {
        try await ProjectIO.commit {
            guard try AgentLocation(binding.root)==binding.location else{throw Problem("项目已改变，未保存。")}
            var form=try operation.form(base:base)
            form["base"]=base.id
            form["expected_project"]=binding.location.identity
            if let latest {form["expected_latest"]=latest}
            if let review,let latest {
                if let draft=review.draft {
                    guard let id=draft.revision,try draft.store.read(draft.name)?.revision==id else{throw Problem("草稿已更新，请重新核对。")}
                }
                review.bind(&form)
                // Losing stdout after publish is not a rejection. The exact next
                // receipt, not a matching filename or head, decides the outcome.
                _=try? Core.call(["desktop",binding.root.path],form)
                let n=latest+1
                guard try AgentLocation(binding.root)==binding.location,
                      let info=try? object(Data(contentsOf:binding.root.appendingPathComponent("versions/\(n)/receipt.json"))),
                      let action=info["owner_action"] as? Object,action["id"] as? String==review.id.uuidString,
                      action["base"] as? Int==base.id,action["op"] as? String==form["op"] as? String,
                      info["state"] as? String==(operation.saving ? "edited":"restored") else{throw Problem("未取得匹配的操作回执，请重新核对。")}
                // Only retire the exact checkpoint, after the matching receipt.
                if let draft=review.draft,draft.revision != nil {_=try? draft.store.change(draft,nil)}
                return n
            }
            guard review==nil else{throw Problem("缺少版本号")}
            let response=try Core.call(["desktop",binding.root.path],form)
            guard let number=response["version"] as? Int,number>base.id else{throw Problem("缺少版本回执，请重新核对。")}
            return number
        }
    }
}
