import SwiftUI

// Nothing here is a model tool. Only an explicit, same-scope DirectReference
// can enter previousDirect. Classic records never enter the dialogue store.
struct DirectReference {
    let target:DirectTarget
    let index:Int
}

struct DirectFlight:Codable,Identifiable {
    let id:UUID
    let folder:UUID
    let date:Date
    let goal:String
    var notes:[String]
}
struct FlightReview:Identifiable {
    let id:UUID
    let flight:DirectFlight?
    let status:String
    let answer:String?
    var progress:TurnProgress?=nil
    func label(_ ordinal:Int)->String {inputLabel(ordinal,progress)}
}

private func inputLabel(_ ordinal:Int,_ progress:TurnProgress?)->String {
    let prefix=ordinal==1 ? "请求 1":"补充 \(ordinal)"
    guard let progress else{return prefix+" · 送达情况未知"}
    if ordinal<=progress.answered {return prefix+" · 所在请求已有模型响应"}
    return prefix+(ordinal<=progress.recorded ? " · 核心已收录，未确认响应":" · 未确认收录")
}

@MainActor extension Desk {
    var canTalk:Bool {rooms?.mode != .paused || (isDirect && rooms?.directWhilePaused==true)}
    private var markers:URL {directHome.appendingPathComponent("Recovery",isDirectory:true)}
    private func marker(_ id:UUID)->URL {markers.appendingPathComponent(id.uuidString+".json")}
    private func record(_ item:DirectFlight)throws {
        let bytes=try JSONEncoder().encode(item)
        guard bytes.count<=RecoveryReader.limit else{throw Problem("文字超过恢复记录上限，请分轮发送。")}
        try bytes.write(to:marker(item.id),options:.atomic)
        flight=item
    }
    func beginFlight(_ text:String,root:URL,id:UUID)throws {
        guard isDirect,let folder=UUID(uuidString:root.lastPathComponent) else{throw Problem("缺少小窗运行位置。")}
        try FileManager.default.createDirectory(at:markers,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try record(DirectFlight(id:id,folder:folder,date:Date(),goal:text,notes:[]))
    }
    func recordSupplement(_ text:String,ordinal:Int)throws {
        guard var item=flight,item.id==engine?.runID,item.notes.count+2==ordinal else{throw Problem("请核对小窗任务。")}
        item.notes.append(text)
        try record(item)
    }
    func endFlight(saved:Bool){
        if saved,let item=flight {try? FileManager.default.removeItem(at:marker(item.id))}
        flight=nil
        refreshRecovery()
    }
    private func markerIDs()throws->[UUID]{
        guard FileManager.default.fileExists(atPath:markers.path) else{return []}
        return try FileManager.default.contentsOfDirectory(atPath:markers.path).compactMap{ name in
            guard name.hasSuffix(".json"),let id=UUID(uuidString:String(name.dropLast(5))),id != flight?.id else{return nil}
            return id
        }
    }
    func refreshRecovery(){pendingRecovery=(try? markerIDs().isEmpty) != true}
    func reviews()async throws->[FlightReview]{
        let files=try markerIDs().map{($0,marker($0))},home=directHome
        // Never queue recovery behind project reads. One damaged marker must
        // not hide the remaining requests or make them impossible to dismiss.
        return await Task.detached {
            files.map {id,file in
                RecoveryReader.review(id,marker:file,home:home)
            }.sorted{($0.flight?.date ?? .distantPast) > ($1.flight?.date ?? .distantPast)}
        }.value
    }
    func dismissReview(_ item:FlightReview)throws {
        guard isDirect,flight?.id != item.id else{throw Problem("仍在运行。")}
        let file=marker(item.id)
        let attrs=try FileManager.default.attributesOfItem(atPath:file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else{
            throw Problem("恢复记录不是普通文件，已保留原件。")
        }
        if item.flight==nil {
            // Never discard an unreadable request. Only an explicit dismissal
            // takes its file out of the active list; don't overwrite an archive.
            try FileManager.default.moveItem(at:file,to:file.appendingPathExtension("unreadable"))
        }else{try FileManager.default.removeItem(at:file)}
        refreshRecovery()
    }
    func stageOutline(_ preview:RecoveryReader.Preview)throws {
        guard isDirect,!locked,direct.text.isEmpty,directReference==nil,!draftUnreadable else{
            throw Problem("请先处理小窗当前任务、引用和草稿。")
        }
        editDirect(preview.outline)
        direct.target=nil
        direct.issue="仅填入版本和状态。请核对文字与接收方，再确认发送。"
    }
    func reference(_ index:Int)throws {
        let target=directTarget
        guard isDirect,!locked,index>=eligibleStart(target),index<recentStart(target) else{throw Problem("这条记录不属于当前连续对话。")}
        directReference=DirectReference(target:target,index:index)
    }
}

// Lightweight, on-demand, read-only inspection. No project boot, locks, file
// snapshots, history replay, or rendering of content from a project.
enum RecoveryReader {
    struct Index:Decodable {
        let places:[Place]
        let unsent:String?
    }
    struct Preview {
        let heading:String
        let status:String
        let goal:String?
        let answer:String?
        var progress:TurnProgress?=nil
        var outline:String {
            "我正在从小窗恢复 Classic。\(heading)；\(status)。请先帮我判断如何继续，不要重做上次的操作。"
        }
    }
    static func review(_ id:UUID,marker:URL,home:URL)->FlightReview {
        guard let item=try? JSONDecoder().decode(DirectFlight.self,from:read(marker)),item.id==id else{
            return FlightReview(id:id,flight:nil,status:"记录无法读取或编号不符 · 结果未知",answer:nil)
        }
        let path=home.appendingPathComponent(item.folder.uuidString,isDirectory:true)
        var progress:TurnProgress?
        var state="没有匹配的回执 · 结果未知",answer:String?
        if let data=try? read(path.appendingPathComponent("receipt.json")),
           let receipt=try? object(data),receipt["run_id"] as? String==id.uuidString {
            progress=TurnProgress(receipt,count:item.notes.count+1)
            if receipt["state"] as? String=="conversation",let reply=receipt["answer"] as? String {
                state="找到本轮回复 · 可能已写入对话"
                answer=reply
            }else if receipt["state"] as? String=="stopped" {state=Provider.stopNotice(receipt)}
        }
        return FlightReview(id:id,flight:item,status:state,answer:answer,progress:progress)
    }
    static let limit=16*1024*1024
    static func read(_ url:URL)throws->Data {
        let attrs=try FileManager.default.attributesOfItem(atPath:url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,(attrs[.size] as? NSNumber)?.intValue ?? Int.max <= limit else{
            throw Problem("记录太大或不是普通文件，已跳过。")
        }
        let handle=try FileHandle(forReadingFrom:url)
        defer{try? handle.close()}
        guard let data=try handle.read(upToCount:limit+1),data.count<=limit else{throw Problem("没有可用的记录。")}
        return data
    }
    static func index(_ storage:URL)throws->Index {
        let url=storage.appendingPathComponent("library.json")
        if !FileManager.default.fileExists(atPath:url.path){return Index(places:[],unsent:nil)}
        return try JSONDecoder().decode(Index.self,from:read(url))
    }
    static func preview(_ place:Place)throws->Preview {
        let fm=FileManager.default
        guard place.path.hasPrefix("/") else{throw Problem("项目位置无效。")}
        let versions=URL(fileURLWithPath:place.path,isDirectory:true).appendingPathComponent("versions",isDirectory:true)
        func directory(_ url:URL)throws{
            guard try fm.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType == .typeDirectory else{throw Problem("项目目录不可用。")}
        }
        try directory(versions.deletingLastPathComponent())
        try directory(versions)
        let names=try fm.contentsOfDirectory(atPath:versions.path)
        guard let n=names.compactMap({Int($0)}).max(),n>=0 else{throw Problem("未找到项目版本。")}
        let folder=versions.appendingPathComponent(String(n),isDirectory:true)
        try directory(folder)
        let request=try? object(read(folder.appendingPathComponent("request.json")))
        let command=request?["request"] as? Object
        let heading="上次记录基线 v\(place.base) · 最新编号 v\(n)"
        let goal=command?["goal"] as? String
        let unknown=Preview(heading:heading,status:"缺少可核对的回执，结果未知",goal:goal,answer:nil)
        guard let receipt=try? object(read(folder.appendingPathComponent("receipt.json"))),
              let state=receipt["state"] as? String else{return unknown}
        // Init, edit and restore receipts use the directory number only.
        let local=["imported","edited","restored"].contains(state)
        guard (local && receipt["version"]==nil) || receipt["version"] as? Int==n else{return unknown}
        let labels=["conversation":"已有对话回复","review":"候选稿待审阅","stopped":"已停止，请核对草稿", "unsaved":"未保存",
                    "edited":"已手动保存","restored":"已恢复版本","returned":"已返回版本","imported":"已导入"]
        guard let status=labels[state] else{return unknown}
        let answer=["conversation","review","returned"].contains(state) ? receipt["answer"] as? String:nil
        return Preview(heading:heading,status:status,goal:goal,answer:answer,progress:place.pending?.progress(receipt))
    }
}

struct RecoveryView:View {
    @ObservedObject var desk:Desk
    @Environment(\.dismiss) private var dismiss
    @ViewState private var tab=0
    @ViewState private var records=[FlightReview]()
    @ViewState private var library:RecoveryReader.Index?
    @ViewState private var selected:Place?
    @ViewState private var preview:RecoveryReader.Preview?
    @ViewState private var issue:String?
    @ViewState private var query=""
    @ViewState private var loading=false
    @ViewState private var task:Task<Void,Never>?
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            HStack{
                Label("恢复",systemImage:"lifepreserver").font(.title2.bold())
                Spacer()
                Button("完成"){dismiss()}.keyboardShortcut(.cancelAction)
            }
            Text("本机查看。核对回执和外部结果后再行动；关闭此页不会重发任务。")
                .font(.callout).foregroundStyle(.secondary)
            Picker("查看",selection:$tab){
                Text("中断任务").tag(0)
                Text("小窗旧话").tag(1)
                Text("Classic 进度").tag(2)
            }.labelsHidden().pickerStyle(.segmented)
            if let issue {Text(verbatim:issue).foregroundStyle(.red).textSelection(.enabled)}
            if loading {ProgressView().controlSize(.small)}
            ScrollView {
                LazyVStack(alignment:.leading,spacing:14){
                    switch tab {
                    case 0: interrupted
                    case 1: earlier
                    default: projects
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(20).frame(width:510,height:485)
        .onAppear{reload()}
        .onChange(of:tab){_,_ in reload()}
        .onChange(of:desk.engine?.runID){_,run in if run==nil && tab==0 {reload()}}
        .onDisappear{task?.cancel()}
    }
    private func attempt(_ work:()throws->Void){
        do{issue=nil;try work()}catch{issue=error.localizedDescription}
    }
    private func reload(){
        task?.cancel();loading=false;issue=nil
        if tab==0 {records=[]}
        if tab != 1 {load(nil)}
    }
    private func load(_ place:Place?){
        task?.cancel();selected=place;preview=nil;loading=true;issue=nil
        let store=desk.storage,showRecords=tab==0
        task=Task{
            defer{if !Task.isCancelled {loading=false}}
            do{
                if showRecords {
                    let list=try await desk.reviews()
                    if !Task.isCancelled {records=list}
                }else if let place {
                    let data=try await Task.detached{try RecoveryReader.preview(place)}.value
                    if !Task.isCancelled {preview=data}
                }else{
                    let list=try await Task.detached{try RecoveryReader.index(store)}.value
                    if !Task.isCancelled {library=list}
                }
            }catch{if !Task.isCancelled{issue="记录无法读取，原件保留。"+error.localizedDescription}}
        }
    }
    @ViewBuilder private func passage(_ label:String,_ text:String?)->some View {
        if let text,!text.isEmpty {
            VStack(alignment:.leading,spacing:5){
                Text(label).font(.caption.bold()).foregroundStyle(.secondary)
                Text(verbatim:text).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    @ViewBuilder private var interrupted:some View {
        if records.isEmpty && !loading && issue==nil {Text("没有可显示的待核对任务。可以查找小窗旧话，或查看 Classic 的进度。").foregroundStyle(.secondary)}
        ForEach(records){item in
            if let flight=item.flight {
                Text(flight.date.formatted()).font(.caption)
                Text(item.status).font(.headline)
                passage(item.label(1),flight.goal)
                ForEach(flight.notes.indices,id:\.self){i in passage(item.label(i+2),flight.notes[i])}
                passage("回执中的回复",item.answer)
            }else{
                Text(item.status).font(.headline).foregroundStyle(.orange)
                Text("任务 \(item.id.uuidString.prefix(8)) · 请先核对外部结果。收起后原文件仍保留在本机。").textSelection(.enabled)
            }
            Button(item.flight==nil ? "已核对，收起并保留原件":"已核对，移除此条恢复记录"){
                attempt{try desk.dismissReview(item);records.removeAll{$0.id==item.id}}
            }
            Divider()
        }
    }
    @ViewBuilder private var earlier:some View {
        let target=desk.directTarget
        let start=desk.eligibleStart(target),recent=desk.recentStart(target)
        Text("下次自动带入最近 \(desk.dialogue.count-recent) 条。这里只列出同一账户和授权范围内更早的连续记录。可额外引用一条，随下一次发送。")
        TextField("搜索旧话",text:$query).textFieldStyle(.roundedBorder)
        if start==recent {Text("没有更早的可引用记录。").foregroundStyle(.secondary)}
        ForEach(Array((start..<recent).reversed()),id:\.self){i in
            let line=desk.dialogue[i]
            if query.isEmpty || line.text.localizedCaseInsensitiveContains(query){
                passage(line.role=="user" ? "我":"OrdinX",line.text)
                Button("引用这条"){attempt{try desk.reference(i);dismiss()}}.disabled(desk.locked)
                Divider()
            }
        }
    }
    @ViewBuilder private var projects:some View {
        if let selected {
            Button("返回最近项目"){load(nil)}
            Text(verbatim:selected.title).font(.headline)
            if let preview {
                passage("可带回小窗的文字 · 仅版本和状态",preview.outline)
                Button("放进空白草稿"){attempt{try desk.stageOutline(preview);dismiss()}}
                Divider()
                if preview.progress==nil {passage("任务 · 仅本机",preview.goal)}
                passage("回复 · 仅本机",preview.answer)
            }
            // Available even if the project volume is missing. Never include
            // the text in the cross-scope outline or assume a newer run settled it.
            if let inputs=selected.pending {
                Text("上次提交 · v\(inputs.version) · 仅本机").font(.headline)
                ForEach(inputs.texts.indices,id:\.self){i in
                    passage(inputLabel(i+1,preview?.progress),inputs.texts[i])
                }
            }
            passage("上次保存的输入 · 送达情况待核对",selected.input)
        }else if let library {
            Text("选一个项目，查看磁盘上最新编号的记录。不会打开 Classic 或载入工作文件。")
            passage("未发文字 · 仅本机",library.unsent)
            if library.places.isEmpty {Text("没有已保存的项目记录。")}
            ForEach(library.places.indices,id:\.self){i in
                let place=library.places[i]
                Button{load(place)}label:{
                    VStack(alignment:.leading){
                        Text(verbatim:place.title).font(.headline).lineLimit(2)
                        Text(verbatim:place.path).font(.caption).lineLimit(1).truncationMode(.middle)
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(6)
                }
            }
        }
    }
}
