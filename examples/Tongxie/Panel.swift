import AppKit
import SwiftUI

// A single writing test. The draft belongs to the writer. Only hand-written
// slips and proposals go through the bridge; no connection to a model or network.
struct Slip: Codable {
    var id: String
    var scope: String
    var quote: String
    var question: String
}
struct Reply: Codable, Equatable {
    var id: String
    var note: String
    var line: String
}
enum Paper {
    static let folder = Bundle.main.bundleURL.deletingLastPathComponent()
    static func url(_ name:String) -> URL { folder.appendingPathComponent(name) }
    static let draft = url("手稿.txt"), slip = url("纸条.json"), reply = url("回稿.json")
    static let listening = url(".waiting"), receipt = url(".window")
    static func read<T:Decodable>(_ url:URL, _ type:T.Type) -> T? {
        guard let data = try? Data(contentsOf:url) else {return nil}
        return try? JSONDecoder().decode(type,from:data)
    }
    static func write<T:Encodable>(_ item:T, to url:URL) throws {
        try JSONEncoder().encode(item).write(to:url,options:.atomic)
    }
}

private let ink = Color(red:0.14,green:0.19,blue:0.18)
private let accent = Color(red:0.12,green:0.36,blue:0.32)
private let muted = Color(red:0.35,green:0.39,blue:0.37)
private let cream = Color(red:0.98,green:0.974,blue:0.95)
private let sea = Color(red:0.92,green:0.945,blue:0.92)
private func song(_ size:CGFloat) -> NSFont { NSFont(name:"Songti SC",size:size) ?? NSFont.systemFont(ofSize:size) }

@MainActor final class Desk: NSObject, ObservableObject, NSTextViewDelegate {
    weak var editor: NSTextView?
    @Published var count = 0
    @Published var selected = 0
    @Published var question = ""
    @Published var offer:Reply?
    @Published var slip:Slip?
    @Published var listening = false
    @Published var issue = ""
    @Published var saved = true
    @Published var applied = false
    var lastSaved = ""
    var visibleID = ""
    var unreadable = false
    var handedAt:Date?
    var before = "", after = ""
    override init(){
        super.init()
        if FileManager.default.fileExists(atPath:Paper.draft.path) {
            do { lastSaved = try String(contentsOf:Paper.draft,encoding:.utf8) }
            catch { unreadable = true; issue = "手稿读不到，已停止写入。" }
        }
        count = lastSaved.count
        slip = Paper.read(Paper.slip,Slip.self)
        refresh()
    }
    var outstanding:Bool {slip != nil && slip?.id != offer?.id}
    func refresh(){
        let expiry = Paper.read(Paper.listening,Double.self) ?? 0
        let live = Date().timeIntervalSince1970 < expiry || (handedAt.map{Date().timeIntervalSince($0) < 22} ?? false) && outstanding && listening
        if listening != live {listening = live}
        guard let next = Paper.read(Paper.reply,Reply.self), next != offer else{return}
        if next.id == (slip?.id ?? "start") || (next.id == "start" && offer == nil) {
            if next.id == slip?.id {handedAt = nil; listening = Date().timeIntervalSince1970 < expiry}
            applied = false; offer = next
        }
    }
    func textDidChange(_ notification:Notification){
        guard let e = editor,!unreadable else{return}
        count = e.string.count
        if e.string != after {applied = false}
        save()
    }
    func textViewDidChangeSelection(_ notification:Notification){
        guard let e = editor else{return}
        selected = e.selectedRange().length
    }
    func save(){
        guard let e = editor,!unreadable else{return}
        do {
            if FileManager.default.fileExists(atPath:Paper.draft.path) {
                guard try String(contentsOf:Paper.draft,encoding:.utf8) == lastSaved else {
                    saved = false; issue = "文件有其他修改，未覆盖。请先复制手稿。"; return
                }
            }
            try e.string.write(to:Paper.draft,atomically:true,encoding:.utf8)
            lastSaved = e.string; saved = true; issue = ""
        }catch {saved = false; issue = "未保存，请先复制手稿。"}
    }
    func insert(_ text:String, replacing:Bool){
        guard let e = editor,!unreadable,!text.isEmpty else{return}
        let end = (e.string as NSString).length
        let range = replacing ? e.selectedRange():NSRange(location:end,length:0)
        if replacing && range.length == 0 {return}
        let value = (replacing || end == 0 ? "":"\n\n") + text
        before = e.string
        e.window?.makeFirstResponder(e)
        e.breakUndoCoalescing()
        guard e.shouldChangeText(in:range,replacementString:value) else{return}
        e.textStorage?.replaceCharacters(in:range,with:value)
        e.didChangeText()
        e.setSelectedRange(NSRange(location:range.location+(value as NSString).length,length:0))
        e.scrollRangeToVisible(e.selectedRange())
        e.breakUndoCoalescing()
        after = e.string; applied = true
    }
    func takeBack(){
        guard applied,let e = editor,e.string == after else{return}
        e.insertText(before,replacementRange:NSRange(location:0,length:(after as NSString).length))
        applied = false
    }
    func hand(){
        guard let e = editor,!outstanding,!unreadable else{return}
        let range = e.selectedRange(), part = range.length > 0
        let text = part ? (e.string as NSString).substring(with:range) : e.string
        let q = question.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty || !q.isEmpty else{return}
        guard text.utf8.count + q.utf8.count <= 24000 else {issue = "纸条太长，请选一小段。";return}
        let item = Slip(id:UUID().uuidString,scope:part ? "选段":(text.isEmpty ? "仅问题":"全文"),quote:text,question:q)
        do {
            try Paper.write(item,to:Paper.slip)
            handedAt = Date();slip = item;question = ""; if saved {issue = ""}
        }catch {issue = "未能放下纸条，请重试。"}
    }
    func back(){
        let id = ProcessInfo.processInfo.environment["ORDINX_HOST_ID"] ?? "local.ordinx.public"
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier:id)
        guard apps.count == 1, apps[0].activate(options:[]) else {
            issue = "请手动切回 OrdinX。"; return
        }
    }
}

private struct Page:NSViewRepresentable {
    let desk:Desk
    func makeNSView(context:Context)->NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let v = scroll.documentView as! NSTextView
        scroll.drawsBackground = false; scroll.hasHorizontalScroller = false;scroll.autohidesScrollers = true
        v.drawsBackground = false;v.allowsUndo = true;v.isRichText = false;v.isEditable = !desk.unreadable
        v.isAutomaticQuoteSubstitutionEnabled = false;v.isAutomaticSpellingCorrectionEnabled = false
        v.textContainerInset = NSSize(width:0,height:5)
        v.textContainer?.lineFragmentPadding = 0
        v.font = song(21);v.textColor = NSColor(ink);v.insertionPointColor = NSColor(accent)
        let p = NSMutableParagraphStyle();p.lineSpacing = 9
        v.defaultParagraphStyle = p
        v.string = desk.lastSaved
        v.typingAttributes = [.font:song(21),.paragraphStyle:p,.foregroundColor:NSColor(ink)]
        v.setSelectedRange(NSRange(location:(v.string as NSString).length,length:0))
        v.delegate = desk;desk.editor = v
        return scroll
    }
    func updateNSView(_ view:NSScrollView,context:Context){}
}
private struct Filled:ButtonStyle {
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(.system(size:14,weight:.medium)).padding(.horizontal,16).frame(height:35)
            .foregroundStyle(.white).background(accent.opacity(configuration.isPressed ? 0.72:1),in:RoundedRectangle(cornerRadius:8))
    }
}
private struct Panel:View {
    @ObservedObject var d:Desk
    var cannotHand:Bool {d.unreadable || d.outstanding || (d.count == 0 && d.question.isEmpty)}
    var body:some View {
        HStack(spacing:0){
            VStack(alignment:.leading,spacing:19){
                HStack{
                    Image(systemName:"book.pages").font(.system(size:20)).foregroundStyle(accent)
                    Text("同写").font(.system(size:17,weight:.medium))
                    Spacer()
                    Text("手稿.txt").font(.callout).foregroundStyle(muted)
                    Button{NSWorkspace.shared.open(Paper.folder)}label:{Image(systemName:"folder")}.buttonStyle(.plain).help("打开手稿所在文件夹")
                }
                Divider()
                Text("第一章").font(Font(song(29))).padding(.top,12)
                ZStack(alignment:.topLeading){
                    Page(desk:d)
                    if d.count == 0 {Text("从一句话开始……").font(Font(song(20))).foregroundStyle(muted.opacity(0.64)).padding(.leading,5).padding(.top,6).allowsHitTesting(false)}
                }
                Divider()
                HStack{Text("\(d.count) 字");Spacer();Text(d.issue.isEmpty ? (d.count == 0 ? "落笔后自动存到本机":"已存到本机"):d.issue).foregroundStyle(d.issue.isEmpty ? muted:.red)}.font(.callout).foregroundStyle(muted)
            }.padding(.horizontal,38).padding(.vertical,27).frame(maxWidth:.infinity,maxHeight:.infinity).background(cream)
            Divider()
            VStack(alignment:.leading,spacing:16){
                HStack{Image(systemName:"pencil.line");Text("页边").font(.headline);Spacer();Text("OrdinX").font(.callout)}.foregroundStyle(accent)
                Divider()
                ScrollView{
                    VStack(alignment:.leading,spacing:16){
                        if let r = d.offer {
                            Text(r.id == "start" ? "我的试笔":"我的回稿").font(.callout).foregroundStyle(muted)
                            if !r.line.isEmpty {
                                Text(verbatim:r.line).font(Font(song(21))).lineSpacing(7).textSelection(.enabled)
                                if !d.applied {
                                    HStack(spacing:14){
                                        Button(d.count == 0 ? "写入正文":"接到文末"){d.insert(r.line,replacing:false)}.buttonStyle(Filled())
                                        if d.selected > 0 {Button("替换选段"){d.insert(r.line,replacing:true)}.buttonStyle(.plain).foregroundStyle(accent)}
                                    }
                                }else{Button("撤回这次写入"){d.takeBack()}.buttonStyle(.plain).foregroundStyle(accent)}
                            }
                            if !r.note.isEmpty {Text(verbatim:r.note).font(.system(size:15)).lineSpacing(6).textSelection(.enabled)}
                        }else {Text("回稿会放在这里，不会改动左边的字。").foregroundStyle(muted)}
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,4).onChange(of:d.offer?.id,initial:true){_,value in d.visibleID = value ?? ""}
                }
                Divider()
                if d.outstanding,let s = d.slip {
                    Text("你的纸条 · \(s.scope)").font(.headline)
                    Text(verbatim:[s.quote,s.question].filter{!$0.isEmpty}.joined(separator:"\n")).lineLimit(4).textSelection(.enabled)
                    if d.listening {Text("纸条已放下，等我接着写。").foregroundStyle(muted)}
                    else {Text("纸条已留在本机。若还没收到回稿，在原对话说「看纸条」。").lineSpacing(4).foregroundStyle(muted)}
                    Button("回到 OrdinX"){d.back()}.buttonStyle(Filled())
                }else {
                    Text(d.selected > 0 ? "只递选段和问题":(d.count == 0 ? "也可以直接给我一个题目":"递出全文和问题 · 选中可只递一段")).font(.callout).foregroundStyle(muted)
                    TextField("想怎么写？比如：替我接一句",text:$d.question,axis:.vertical).lineLimit(2...4).font(.system(size:14)).textFieldStyle(.plain).padding(12).background(.white.opacity(0.83),in:RoundedRectangle(cornerRadius:8))
                    HStack{Button("递给我"){d.hand()}.buttonStyle(Filled()).disabled(cannotHand).opacity(cannotHand ? 0.42:1)
                        Spacer();if d.listening {Text("我在等你的纸条").foregroundStyle(accent).font(.callout)} }
                    Text(d.listening ? "只在这次试写中等一会儿。":"纸条留在本机，递出后请在原对话说「看纸条」。").font(.callout).lineSpacing(3).foregroundStyle(muted)
                }
            }.padding(.horizontal,25).padding(.vertical,28).frame(width:322).frame(maxHeight:.infinity,alignment:.topLeading).background(sea)
        }.frame(minWidth:782,minHeight:490).foregroundStyle(ink).preferredColorScheme(.light)
    }
}

@MainActor final class App:NSObject, NSApplicationDelegate, NSWindowDelegate {
    let desk = Desk()
    var window:NSWindow!
    var last = ""
    func applicationDidFinishLaunching(_ note:Notification){
        let menu = NSMenu(), app = NSMenu(), edit = NSMenu(title:"编辑")
        menu.addItem(withTitle:"同写",action:nil,keyEquivalent:"").submenu = app
        app.addItem(withTitle:"退出同写",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        for (label,selector,key) in [("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            edit.addItem(withTitle:label,action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        menu.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu = edit;NSApp.mainMenu = menu
        window = NSWindow(contentViewController:NSHostingController(rootView:Panel(d:desk)))
        window.title = "同写 · 试写";window.delegate = self;window.isReleasedWhenClosed = false;window.isRestorable = false
        window.styleMask = [.titled,.closable,.resizable,.miniaturizable];window.setContentSize(NSSize(width:951,height:610));window.center()
        window.makeKeyAndOrderFront(nil);NSApp.activate()
        DispatchQueue.main.async {self.window.makeFirstResponder(self.desk.editor)}
        Timer.scheduledTimer(withTimeInterval:0.35,repeats:true){ [weak self] _ in
            MainActor.assumeIsolated {self?.tick()}
        }
    }
    func tick(){
        desk.refresh()
        if let e = desk.editor, !e.hasMarkedText(),desk.saved,e.string != desk.lastSaved {desk.textDidChange(Notification(name:NSText.didChangeNotification))}
        let visible = window.isVisible && window.isOnActiveSpace && window.occlusionState.contains(.visible) && !window.isMiniaturized
        let state = "pid=\(ProcessInfo.processInfo.processIdentifier) visible=\(visible) key=\(window.isKeyWindow) editor=\(desk.editor?.window === window) rendered=\(desk.visibleID)"
        if state != last {try? state.write(to:Paper.receipt,atomically:true,encoding:.utf8);last = state}
        #if TEST
        test(self)
        #endif
    }
    func confirmExit()->Bool {
        if desk.saved && desk.question.isEmpty {return true}
        let alert = NSAlert();alert.messageText = "还有未保存的手稿或未递出的问题。"
        alert.addButton(withTitle:"继续写");alert.addButton(withTitle:"放弃并退出")
        return alert.runModal() == .alertSecondButtonReturn
    }
    func windowShouldClose(_ sender:NSWindow)->Bool {confirmExit()}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply { (!window.isVisible || confirmExit()) ? .terminateNow:.terminateCancel }
    func applicationWillTerminate(_ note:Notification){try? FileManager.default.removeItem(at:Paper.receipt)}
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
}
@main enum Entry {
    @MainActor static func main(){
        let app = NSApplication.shared, delegate = App()
        app.setActivationPolicy(.regular);app.delegate = delegate
        withExtendedLifetime(delegate){app.run()}
    }
}
