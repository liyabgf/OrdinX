import SwiftUI

// The wire carries page handles only. Keep the comparison and the exact text
// offered for editing on the host, until the next page or session change.
struct ReviewIndex:Sendable {
    let number:Int
    let rows:[[String]]
    let tags:[String]
    let summary:String
    init(_ folder:LiveFolder,_ base:Int,_ n:Int,_ latest:Int,_ job:ProjectJob)throws {
        let result=try Core.call(["desktop",folder.path],["op":"compare","from":n,"base":base,"expected_latest":latest],reading:job)
        guard let changes=result["rows"] as? [[String]],let stamps=result["tags"] as? [String],stamps.count==2,
              changes.allSatisfy({$0.count==2}) else{throw Problem("对照失败")}
        rows=changes;tags=stamps;number=n
        let counts=Dictionary(grouping:changes,by:{$0[1]})
        summary="新增 \(counts["added"]?.count ?? 0) · 修改 \(counts["modified"]?.count ?? 0) · 移除 \(counts["removed"]?.count ?? 0)"
    }
    func label(_ i:Int)->String {
        ["added":"新增","modified":"修改","removed":"移除"][rows[i][1]] ?? "变动"
    }
    func diff(_ folder:LiveFolder,_ base:Int,_ i:Int)->String {
        let name=rows[i][0],kind=rows[i][1]
        func lines(_ n:Int)->[String]? {
            let path="versions/\(n)/files/"+name
            guard let r=try? folder.read(path,listing:false,offset:0),r["next"]==nil,
                  let text=r["text"] as? String,text.utf8.count<=16384,!text.utf8.contains(0) else{return nil}
            if text.isEmpty {return []}
            return text.components(separatedBy:"\n")
        }
        guard let a=kind=="added" ? []:lines(base),let b=kind=="removed" ? []:lines(number) else{
            return "目录、二进制、读取失败或超过 16 KiB，无法展示文本差异。整版操作仍包含此项。"
        }
        // One contiguous changed span: linear even on adversarial input.
        var start=0,end=0
        let overlap=min(a.count,b.count)
        while start<overlap && a[start].utf8.elementsEqual(b[start].utf8){start+=1}
        while end<overlap-start && a[a.count-end-1].utf8.elementsEqual(b[b.count-end-1].utf8){end+=1}
        if start==a.count && start==b.count {return "文本无差异（空文件或执行权限变化）。"}
        let old=a[start..<(a.count-end)],new=b[start..<(b.count-end)]
        let header="从第 \(start+1) 行起，整体替换以下区段（含区段内未变行）\n"
        let delta=old.map{"− "+$0}+new.map{"＋ "+$0}
        let body=header+delta.joined(separator:"\n")
        return body.utf8.count<=65536 ? body:"差异行过多，请分别打开两个版本查看。"
    }
}
struct ReviewProposal:Sendable {
    enum Source:Sendable {case snapshot(ReviewIndex,Bool), file(String,String)}
    let id=UUID()
    let source:Source
    var draft:DraftSession?
    var offer:ReviewOffer {
        switch source {
        case let .snapshot(index,adopt):return ReviewOffer(ticket:id,label:(adopt ? "采用":"恢复")+"整版 v\(index.number)…",editing:false)
        case .file:return ReviewOffer(ticket:id,label:"编辑当前稿…",editing:true)
        }
    }
    func mutation(_ text:String?)throws->ProjectMutation {
        switch source {
        case let .file(name,old):
            guard let text,text.utf8.count<=DraftBody.limit,!text.utf8.contains(0),!text.utf8.elementsEqual(old.utf8) else{throw Problem("文字无效")}
            return .save(name,text,nil)
        case let .snapshot(index,adopt):
            guard text==nil else{throw Problem("无效操作")}
            return .restore(index.number,adopt:adopt)
        }
    }
    func bind(_ form:inout Object){
        form["action_id"]=id.uuidString
        switch source {
        case let .file(_,old):form["original"]=old;form["op"]="edit"
        case let .snapshot(index,_):form["tags"]=index.tags
        }
    }
    @MainActor func confirm(_ d:Desk,_ text:String?)async->Bool {
        #if PROBE && !OWNER_PREVIEW
        return Self.approve
        #else
        let title:String
        let detail:String
        switch source {
        case let .snapshot(index,adopt):
            title=(adopt ? "采用":"恢复")+"整版 v\(index.number)？"
            detail=index.summary+"（含目录及无法预览的文件）。只在当前稿中存在的项目会从新稿移除。"
        case let .file(name,_):
            title=draft.map{$0.base != d.base ? "用 v\($0.base) 的草稿替换当前文件？":"保存这份修改？"} ?? "保存这份修改？"
            detail="文件：\(name)\n以下是完整新内容："
        }
        let caption="\(d.heading) · 当前稿 v\(d.base) · 回执号 \(id.uuidString.prefix(8))"
        return await ReviewPanel().ask(title,caption,detail,text)
        #endif
    }
    #if PROBE
    @MainActor static var approve=false
    #endif
}

// Do not enter an app-modal loop. The owner can still reach OX, pause, or
// change projects. Closing the channel before confirmation dismisses this panel.
@MainActor final class ReviewPanel:NSObject,NSWindowDelegate {
    private var continuation:CheckedContinuation<Bool,Never>?
    private var panel:NSWindow?
    func ask(_ title:String,_ caption:String,_ detail:String,_ text:String?)async->Bool {
        await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                continuation=reply
                let content=VStack(alignment:.leading,spacing:14){
                    Text(verbatim:title).font(.title2.bold())
                    Text(verbatim:caption).lineLimit(2)
                    Text("将生成一个新的当前稿，保留全部历史。")
                    ScrollView {
                        VStack(alignment:.leading,spacing:10){
                            Text(verbatim:detail).textSelection(.enabled)
                            if let text {
                                Text(verbatim:text.isEmpty ? "（清空文件）":text).font(.body.monospaced()).textSelection(.enabled)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }
                    HStack {
                        Spacer()
                        Button("取消"){self.finish(false)}.keyboardShortcut(.cancelAction)
                        Button("确认生成新版本"){self.finish(true)}
                    }
                }.padding(22).frame(width:520,height:text==nil ? 300:480)
                let window=NSWindow(contentViewController:NSHostingController(rootView:content))
                window.isReleasedWhenClosed=false;window.title="OrdinX · 确认项目变更"
                window.styleMask=[.titled,.closable];window.delegate=self;panel=window
                window.center();window.makeKeyAndOrderFront(nil);NSApp.activate()
            }
        } onCancel:{Task { @MainActor in self.finish(false) }}
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {finish(false);return false}
    private func finish(_ accepted:Bool){
        guard let continuation else{return}
        self.continuation=nil;panel?.delegate=nil;panel?.close();panel=nil
        continuation.resume(returning:accepted)
    }
}
