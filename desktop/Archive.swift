import Foundation
import SwiftUI

// Export an explicit set of user data. Never copy an executable grant, account,
// global browser store or live-directory reference into another environment.
struct SpaceArchive:Codable{
    var format=1
    var items:[Kept]
    var left:[UUID]
    var right:[UUID]
    var log:[SpaceLog]
    var jobs:[Mandate]
    var states=[String:Data]()
    var events=[String:[Data]]()
    var projects=[String:[String:Data]]()
    var places=[Place]()
    var confirmed:[UUID]?
}
@MainActor extension Space{
    func archive(places:[Place])throws->SpaceArchive{
        guard working.isEmpty,rooms?.all.contains(where:{$0.locked || $0.dirty}) != true else{throw Problem("请先保存手稿，等待运行结束后再导出")}
        let items=try shelf.all().map{entry in var copy=entry;copy.joint=nil;return copy}
        let fm=FileManager.default
        var data=SpaceArchive(items:items,left:state.left,right:state.right,log:state.log,jobs:state.jobs)
        data.confirmed=state.confirmed
        for entry in items where entry.program != nil{
            let dir=Programs.shared.directory(entry,shelf)
            let file=dir.appendingPathComponent("state.json")
            if fm.fileExists(atPath:file.path){data.states[entry.address]=try Data(contentsOf:file)}
            if fm.fileExists(atPath:dir.path){
                data.events[entry.address]=try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil).filter{$0.pathExtension=="event"}.map{try Data(contentsOf:$0)}
            }
        }
        var all=places
        for i in data.jobs.indices {
            if let root=data.jobs[i].context,!all.contains(where:{$0.path==root.path}){
                all.append(Place(path:root.path,title:data.jobs[i].instruction,file:"",base:0,version:0,pane:"对话",input:"",range:nil,citation:nil))
            }
            data.jobs[i].paused=true;data.jobs[i].inFlight=false
        }
        for (idx,place) in all.enumerated(){
            let root=URL(fileURLWithPath:place.path)
            let source=root.appendingPathComponent("versions")
            let token=String(idx)
            var entries=[String:Data]()
            func copy(_ dir:URL,_ prefix:String)throws{
                guard (try dir.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true else{throw Problem("无法导出链接")}
                for f in try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil){
                    let meta=try f.resourceValues(forKeys:[.isRegularFileKey,.isDirectoryKey,.isSymbolicLinkKey])
                    let key=prefix+f.lastPathComponent
                    guard meta.isSymbolicLink != true else{throw Problem("请先处理项目中的链接")}
                    if meta.isDirectory==true{entries[key+"/"]=Data();try copy(f,key+"/")}
                    else if meta.isRegularFile==true{entries[key]=try Data(contentsOf:f)}
                    else{throw Problem("无法导出特殊文件")}
                }
            }
            try copy(source,"")
            data.projects[token]=entries
            data.places.append(Place(path:token,title:place.title,file:place.file,base:place.base,version:place.version,pane:place.pane,input:place.input,range:place.range,citation:place.citation))
            for i in data.jobs.indices where data.jobs[i].context?.path==place.path {data.jobs[i].context=URL(string:"project:"+token)}
        }
        return data
    }
    // Restore into a separate, empty destination. The original library is untouched.
    static func unpack(_ data:SpaceArchive,to folder:URL)throws{
        let fm=FileManager.default
        guard data.format==1,!fm.fileExists(atPath:folder.path) else{throw Problem("请指定一个未使用的新目录")}
        let stage=folder.deletingLastPathComponent().appendingPathComponent(".ox-"+UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:stage)}
        func put(_ bytes:Data,_ path:String)throws{
            let url=stage.appendingPathComponent(path)
            let directory=path.hasSuffix("/")
            try fm.createDirectory(at:directory ? url:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            if !directory{try bytes.write(to:url,options:.withoutOverwriting)}
        }
        let encoder=JSONEncoder()
        for var item in data.items{
            guard item.revision>0 && item.revision<Int.max else{throw Problem("版本无效")}
            item.creator=nil;item.joint=nil
            try put(encoder.encode(item),"Kept/"+item.address+".json")
            if let bytes=data.states[item.address]{
                _=try object(bytes)
                try put(bytes,"Programs/"+item.address+"/state.json")
            }
            for event in data.events[item.address] ?? []{
                _=try object(event)
                try put(event,"Programs/"+item.address+"/"+UUID().uuidString+".event")
            }
        }
        var places=[Place]()
        for (index,p) in data.places.enumerated(){
            guard p.path==String(index),let contents=data.projects[p.path] else{throw Problem("项目索引无效")}
            let base="Restored/"+String(index)
            for (name,bytes) in contents{
                let parts=name.split(separator:"/",omittingEmptySubsequences:false)
                guard !name.isEmpty,!name.hasPrefix("/"),!name.utf8.contains(0),!parts.contains(".."),!parts.contains("."),
                      let first=parts.first,let version=Int(first),version>=0,version<=contents.count else{throw Problem("项目路径无效")}
                try put(bytes,base+"/versions/"+name)
            }
            guard contents["0/receipt.json"] != nil else{throw Problem("缺少项目原件")}
            try put(Data(),base+"/ordinx.lock")
            places.append(Place(path:folder.appendingPathComponent(base).path,title:p.title,file:p.file,base:p.base,version:p.version,pane:p.pane,input:p.input,range:p.range,citation:p.citation))
        }
        var restored=SpaceState()
        restored.left=data.left;restored.right=data.right;restored.log=data.log;restored.confirmed=data.confirmed
        for var job in data.jobs{
            job.paused=true;job.inFlight=false
            if let token=job.context?.absoluteString,token.hasPrefix("project:"),let i=Int(token.dropFirst(8)),places.indices.contains(i){
                job.context=URL(fileURLWithPath:places[i].path)
            }else{job.context=nil}
            restored.jobs.append(job)
        }
        try put(encoder.encode(restored),"Personal.json")
        try put(encoder.encode(Library(places:places,address:Provider().address,model:"",streaming:false,unsent:nil)),"library.json")
        try fm.moveItem(at:stage,to:folder)
    }
}

struct ArchivePanel:View{
    @EnvironmentObject var d:Desk
    @Environment(\.dismiss) var dismiss
    @ViewState var includeProjects=true
    @ViewState var result=""
    @ViewState private var restored:URL?
    private func switchLibrary(_ url:URL){
        guard let rooms=d.rooms,rooms.all.contains(where:{$0===d}) else {result="请重新打开迁移面板。";return}
        let previous=rooms.space
        do {
            try rooms.openSpace(url)
            if rooms.space !== previous {dismiss()}
        }catch{result=error.localizedDescription}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            Text("带走我的空间").font(.title2.bold())
            Text("导出收藏的全部版本、决定、常用布局、程序数据、托付及操作记录。文件为明文，可能包含隐私和历史请求。请妥善保管。")
            Toggle("包含最近项目的版本与对话记录",isOn:$includeProjects)
            Text("托付记录始终包含。自主空间、长期委托、模型密钥、浏览器登录、连接与执行授权不迁移。只恢复自己信任的备份。").foregroundStyle(.secondary)
            if !result.isEmpty{Text(result).textSelection(.enabled)}
            let alternate=d.storage.standardizedFileURL.path != d.defaultStorage.standardizedFileURL.path
            if restored != nil || alternate {
                Text("切换后，对话、模型账户和后台任务随资料库切换。下次启动仍打开默认资料库。")
                    .font(.callout).foregroundStyle(.secondary)
                HStack{
                    if let restored {Button("进入恢复副本"){switchLibrary(restored)}.help(restored.path)}
                    if alternate {Button("返回默认资料库"){switchLibrary(d.defaultStorage)}}
                }
            }
            HStack{
                Button("关闭"){dismiss()}
                Spacer()
                Button("恢复到新目录"){
                    restored=nil
                    let open=NSOpenPanel()
                    guard open.runModal() == .OK,let input=open.url else{return}
                    let out=NSSavePanel();out.nameFieldStringValue="OrdinX 恢复副本"
                    guard out.runModal() == .OK,let folder=out.url else{return}
                    do{
                        let data=try JSONDecoder().decode(SpaceArchive.self,from:Data(contentsOf:input))
                        try Space.unpack(data,to:folder)
                        restored=folder
                        result="恢复副本已创建。当前资料库和自主空间未变。"
                    }catch{result=error.localizedDescription}
                }
                Button("导出"){
                    let panel=NSSavePanel();panel.nameFieldStringValue="OrdinX.json"
                    guard panel.runModal() == .OK,let output=panel.url else{return}
                    do{
                        try d.remember()
                        let data=try d.space.archive(places:includeProjects ? d.recent:[])
                        try JSONEncoder().encode(data).write(to:output,options:.withoutOverwriting)
                        result="已导出 \(data.items.count) 个收藏版本和 \(data.places.count) 个项目。"
                    }catch{result=error.localizedDescription}
                }
            }
        }.padding(24).frame(width:540)
    }
}
