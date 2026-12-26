import SwiftUI

// A fresh process can restore a draft, never a pending send. Reading
// continues off the UI thread so EOF also tears down a blocked renderer.
@MainActor final class ProjectClient:NSObject,NSApplicationDelegate,NSWindowDelegate,ObservableObject {
    @Published var frame:ProjectFrame?
    @Published var editor=ProjectEditor()
    let surface=CommandLine.arguments.dropFirst().first.flatMap(ProjectSurface.init(rawValue:)) ?? .project
    private var window:NSWindow?
    private var closing=false
    @Published private(set) var paper:WritingPaper?
    private var writingWindow:NSWindow?
    @Published private(set) var reading:BrowsePage?
    @Published private(set) var fetching=false
    @Published var file:FileEditor?
    @Published var browsing=false
    func leaveFile(){
        guard let file,!file.saving,!file.deleting,!fetching else{return}
        self.file=nil;reading=nil
        if let root=frame?.catalogue {inspect(root,at:root)}
    }
    private var queuedRead:UUID?
    private var pendingReview:ReviewSubmission?
    @Published private(set) var reviewed:ReviewResult?
    func submit(_ ticket:UUID){
        guard reading?.action?.ticket==ticket,!fetching,editor.canLeave else{return}
        if reading?.action?.editing==true {
            guard let file,file.settled,!file.failed,file.revision != nil else{return}
        }
        reviewed=nil;pendingReview=ReviewSubmission(ticket:ticket,revision:file?.revision);fetching=true;poll()
    }
    func inspect(_ key:UUID,at root:UUID){
        guard file==nil,frame?.catalogue==root,!fetching,!editor.busy,!editor.dirty else{return}
        reviewed=nil;queuedRead=key;fetching=true;poll()
    }
    private var inFlight:ProjectPoll?
    private var timer:Task<Void,Never>?
    private var lastEdit:ContinuousClock.Instant?
    private var firstEdit:ContinuousClock.Instant?
    func edit(_ value:String){
        guard let frame else{return}
        editor.edit(value,at:frame)
        lastEdit = .now
        if firstEdit==nil {firstEdit=lastEdit}
    }
    // Coalesce typing rather than rewriting the whole index on every poll.
    // An explicit send flushes immediately; sustained edits still checkpoint.
    private func nextCommand()->ProjectCommand? {
        guard let frame else{return nil}
        if !editor.busy,editor.dirty,let firstEdit,let lastEdit,
           lastEdit.duration(to:.now) < .milliseconds(350),firstEdit.duration(to:.now) < .seconds(2) {return nil}
        firstEdit=nil;lastEdit=nil
        return editor.request(frame)
    }
    func send(){if let frame {editor.send(frame);poll()}}
    func open(_ id:UUID){if !browsing,paper==nil,let frame {editor.open(id,at:frame);poll()}}
    func showProject(){
        if window==nil {
            let classic=surface == .classicChat
            let panel=NSWindow(contentViewController:NSHostingController(rootView:ProjectView(client:self,classic:classic)))
            panel.delegate=self
            panel.styleMask=[.titled,.closable,.resizable,.miniaturizable]
            panel.title=classic ? "OrdinX · Classic 对话":"OrdinX · 项目对话"
            panel.isRestorable=false;panel.isReleasedWhenClosed=false
            panel.setContentSize(classic ? NSSize(width:1100,height:750):NSSize(width:800,height:670));panel.center()
            window=panel
        }
        window?.makeKeyAndOrderFront(nil)
    }
    func showWriting(){
        if let writingWindow {writingWindow.makeKeyAndOrderFront(nil);return}
        guard let frame,!editor.busy else{return}
        let book=WritingPaper(page:frame.page)
        let view=WritingView(client:self,paper:book)
        let panel=NSWindow(contentViewController:NSHostingController(rootView:view))
        panel.delegate=self;panel.isRestorable=false;panel.isReleasedWhenClosed=false
        panel.styleMask=[.titled,.closable,.resizable,.miniaturizable]
        panel.title="同写 · "+frame.title
        panel.setContentSize(NSSize(width:1020,height:680));panel.center()
        paper=book;writingWindow=panel
        panel.makeKeyAndOrderFront(nil)
    }
    // Add material to the *existing* unsent text. A fresh click on Send or
    // Supplement is still required, including after a run/recipient change.
    func quote(_ book:WritingPaper,at shown:ProjectFrame){
        guard paper===book,let frame,frame.page==book.page,frame.offer==shown.offer,
              frame.input != nil,frame.restriction==nil,!editor.busy,!editor.conflict else{return}
        guard let part=book.selection else{book.notice="请先在手稿中选一段。";return}
        let prefix=editor.text.isEmpty ? "":editor.text+"\n\n"
        let message=prefix+"【同写 · 手稿选段，仅作写作素材】\n"+part+"\n【选段结束】\n"
        guard message.utf8.count<=ProjectFrame.maxText else{book.notice="加上选段超过 16 KiB，请缩短后再引用。";return}
        edit(message)
        book.notice="已加入下方草稿，尚未发送。"
    }
    private func poll(){
        guard !closing,inFlight==nil else{return}
        timer?.cancel();timer=nil
        var request=ProjectPoll(command:nextCommand())
        if request.command==nil,let review=pendingReview {
            request.submit=review;pendingReview=nil
        }else if request.command==nil,let key=queuedRead {
            request.browse=key;queuedRead=nil
        }else if request.command==nil {
            request.checkpoint=file?.request()
        }
        inFlight=request
        DispatchQueue.global().async {
            do {
                var bytes=try JSONEncoder().encode(request);bytes.append(10)
                try FileHandle.standardOutput.write(contentsOf:bytes)
            }catch{_exit(72)}
        }
    }
    private func receive(_ next:ProjectFrame){
        guard !closing else{return}
        guard let request=inFlight,(request.command != nil)==(next.ack != nil) else{_exit(73)}
        inFlight=nil
        if frame?.catalogue != next.catalogue {
            queuedRead=nil;pendingReview=nil;reading=nil;fetching=false
        }else if request.browse != nil {
            reading=next.result;fetching=false
        }
        if let save=request.checkpoint {
            guard let file,save.ticket==file.page.ticket,let reply=next.saved else{_exit(73)}
            file.receive(reply)
            if save.body==nil,reply.success {self.file=nil;reading=nil;queuedRead=next.catalogue;fetching=queuedRead != nil}
        }
        if let submission=request.submit {
            guard next.outcome?.ticket==submission.ticket else{_exit(73)}
            if next.outcome?.committed != nil {file=nil}
            reviewed=next.outcome;reading=nil;fetching=false
        }
        if frame==nil {
            editor.load(next)
            frame=next
            if surface == .writing {showWriting();NSApp.activate()}
        }
        else if frame != next || request.command != nil {editor.receive(next,after:request.command)}
        if frame != next {frame=next}
        if next.focus==true,let panel=writingWindow ?? window {
            if panel.isMiniaturized {panel.deminiaturize(nil)}
            panel.makeKeyAndOrderFront(nil);NSApp.activate()
        }
        #if PROBE
        probe.exercise(next,client:self)
        #endif
        guard inFlight==nil else{return}
        if editor.busy || queuedRead != nil || pendingReview != nil {poll()}
        else {
            timer=Task { [weak self] in
                do {try await Task.sleep(for:.milliseconds(200))}catch{return}
                self?.poll()
            }
        }
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {
        if file != nil || fetching {return false}
        if sender===writingWindow {
            guard paper?.canClose() ?? true else{return false}
            if window?.isVisible==true || window?.isMiniaturized==true {return true}
        }else if writingWindow != nil {sender.orderOut(nil);return false}
        guard !editor.canLeave else{return true}
        let alert=NSAlert()
        alert.messageText="还有未保存的输入或未确认的操作"
        alert.informativeText="关闭会丢失尚未保存的文字，已经接收的任务会继续。"
        alert.addButton(withTitle:"返回查看");alert.addButton(withTitle:"仍然关闭")
        return alert.runModal() == .alertSecondButtonReturn
    }
    func windowWillClose(_ notification:Notification){
        guard let panel=notification.object as? NSWindow else{return}
        if panel===writingWindow {
            writingWindow=nil;paper=nil
            if window?.isVisible==true || window?.isMiniaturized==true {return}
        }
        closing=true;timer?.cancel()
        DispatchQueue.main.async {NSApp.terminate(nil)}
    }
    // Start pipe teardown before AppKit can block during initialization.
    func listen(){
        signal(SIGPIPE,SIG_IGN)
        DispatchQueue.global().async {
            while let line=readLine(){
                guard line.utf8.count<=ProjectFrame.maxReply,
                      let next=try? JSONDecoder().decode(ProjectFrame.self,from:Data(line.utf8)) else{_exit(71)}
                DispatchQueue.main.async{self.receive(next)}
            }
            _exit(0)
        }
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        #if PROBE
        probe.launch()
        #endif
        let menu=NSMenu(),edit=NSMenu(title:"编辑")
        for (label,action,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:label,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        menu.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu=edit
        NSApp.mainMenu=menu
        if surface != .writing {showProject();NSApp.activate()}
        poll()
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if let file,!file.settled {return .terminateCancel}
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
    #if PROBE
    private let probe=ProjectClientProbe()
    func probeStartup(){probe.startup()}
    #endif
}

extension ProjectChoice {
    var label:String {
        let prefix:String
        switch kind {
        case .blank:return hasInput ? "继续未发的新对话":"新对话"
        case .running:prefix="执行中"
        case .updated:prefix="有更新"
        case .parked:prefix="已暂存"
        case .recent:prefix="最近"
        }
        return prefix+"  ·  "+title+(hasInput ? "  ·  有未发文字":"")
    }
}

struct ProjectComposer:View {
    @ObservedObject var client:ProjectClient
    let frame:ProjectFrame
    var writing=false
    private func send(){if client.frame?.offer==frame.offer {client.send()}}
    var body:some View {
        let editor=client.editor
        if !editor.notice.isEmpty {Text(verbatim:editor.notice).font(.callout)}
        if editor.conflict {
            ScrollView{SelectableText(editor.text)}.frame(maxHeight:100)
            Button("放弃本窗修改并重新载入"){client.editor.load(frame)}
        }else if frame.input != nil {
            TextField(writing ? "想怎么写？可先引用左边的选段。":"输入文字 · 草稿随项目保存在本机",text:Binding(get:{client.editor.text},set:{if client.frame?.page==frame.page {client.edit($0)}}),axis:.vertical)
                .lineLimit(2...6).textFieldStyle(.plain).messageKeys(send).padding(13).silver().disabled(editor.busy)
            HStack{
                if editor.tooLong {Text("超过 16 KB，未保存").foregroundStyle(.red)}
                else if editor.saveFailed {Button("重试保存"){client.editor.retry()}}
                else if editor.dirty {Text("正在保存…").font(.caption)}
                else if !editor.text.isEmpty {Text("草稿已保存").font(.caption)}
                Spacer()
                if editor.needsConfirmation {
                    Button("确认当前发送目标"){if client.frame?.offer==frame.offer {client.editor.confirm(frame)}}.disabled(editor.busy)
                }else{
                    Button(frame.run==nil ? (writing ? "递给我":"发送"):"补充",action:send).buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return,modifiers:.command)
                        .disabled(!editor.canSend || frame.restriction != nil)
                }
            }
        }
        Text("模型可读取项目和历史、使用已授权能力。停止本轮：菜单栏 OX → 智能体任务。")
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct ProjectConversation:View {
    let f:ProjectFrame
    var classic=false
    var body:some View {
        ScrollView{
            LazyVStack(alignment:.leading,spacing:18){
                if f.trimmed {Text("这里只显示最近的部分文字").foregroundStyle(.secondary)}
                ForEach(f.rows){row in
                    if classic {ClassicMessage(row:row)}else{VStack(alignment:.leading,spacing:7){
                        Text(verbatim:row.who).font(.headline)
                        if row.who=="OrdinX" {ReplyView(row.body)}
                        else {SelectableText(row.body)}
                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                        .background(row.who=="我" ? mist:Color.white,in:RoundedRectangle(cornerRadius:14))}
                }
                if !f.live.isEmpty {SelectableText(f.live).padding(14)}
            }.frame(maxWidth:readableColumn,alignment:.leading).padding(.vertical,6)
        }.defaultScrollAnchor(.bottom).id(f.page)
        if let run=f.run {
            let pending=f.waiting>0 ? " · \(f.waiting) 条补充待收录":""
            Text(verbatim:"\(run.uuidString.prefix(8))  ·  \(f.phase)"+pending).font(.callout)
        }
        if let issue=f.restriction {Text(verbatim:issue).foregroundStyle(.orange)}
    }
}

struct ProjectView:View {
    @ObservedObject var client:ProjectClient
    let classic:Bool
    var body:some View {
        HStack(spacing:0){
            if classic,let f=client.frame {ClassicRail(client:client,frame:f);Divider()}
            column
        }.preferredColorScheme(.light)
    }
    private var column:some View {
        VStack(alignment:.leading,spacing:12){
            if let f=client.frame {
                HStack{
                    if !classic {Menu("切换项目"){
                        ForEach(f.choices){choice in
                            Button{client.open(choice.id)}label:{Text(verbatim:choice.label)}
                        }
                    }.fixedSize().disabled(f.choices.isEmpty || f.navigationIssue != nil || !client.editor.canLeave || client.paper != nil)
                    .help(client.paper==nil ? "切换项目":"请先关闭同写，再切换项目")}
                    Text(verbatim:f.title).font(.title2.bold()).lineLimit(1)
                    Spacer()
                    BrowseButton(client:client)
                    Button{client.showWriting()}label:{Label("同写",systemImage:"book.pages")}
                        .disabled(client.paper==nil && client.editor.busy)
                    Text("项目对话   /   v\(f.source)").font(.callout.monospacedDigit())
                }
                Text(verbatim:f.destination).foregroundStyle(.secondary).textSelection(.enabled)
                Divider()
                ProjectConversation(f:f,classic:classic)
                if let issue=f.navigationIssue,issue != f.restriction {Text(verbatim:"切换项目："+issue).font(.caption)}
                ProjectComposer(client:client,frame:f).id(f.page)
            }else{ProgressView("正在接入项目…").frame(maxWidth:.infinity,maxHeight:.infinity)}
        }.padding(23).frame(minWidth:540,minHeight:420).background(.white).foregroundStyle(ink).preferredColorScheme(.light)
    }
}
@main struct ClientApp {
    @MainActor static func main(){
        let client=ProjectClient()
        client.listen()
        #if PROBE
        client.probeStartup()
        #endif
        let app=NSApplication.shared
        app.setActivationPolicy(.accessory);app.delegate=client
        withExtendedLifetime(client){app.run()}
    }
}
