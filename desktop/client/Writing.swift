import SwiftUI
import UniformTypeIdentifiers

// The manuscript stays in the trusted client. No path or manuscript is in a
// ProjectPoll. Only a deliberate quotation enters the shared project composer.
@MainActor final class WritingPaper:NSObject,ObservableObject,NSTextViewDelegate {
    let page:UUID
    weak var view:NSTextView?
    @Published private(set) var file:URL?
    @Published private(set) var length=0
    @Published private(set) var selected=false
    @Published private(set) var problem=""
    @Published var notice=""
    private var saved=Data()
    private static let limit=1024*1024
    init(page:UUID){self.page=page}
    var selection:String? {
        guard let view,!view.hasMarkedText(),view.selectedRanges.count==1,
              let range=Range(view.selectedRange(),in:view.string),!range.isEmpty else{return nil}
        return String(view.string[range])
    }
    func textViewDidChangeSelection(_ notification:Notification){
        selected=selection != nil;notice=""
    }
    func textDidChange(_ notification:Notification){
        guard let view,let file else{return}
        length=view.string.count;notice=""
        guard !view.hasMarkedText() else{return}
        let bytes=Data(view.string.utf8)
        guard bytes.count<=Self.limit else{problem="超过 1 MiB，未保存。请缩短或复制手稿。";return}
        do {
            guard try Self.read(file)==saved else{problem="文件在别处改过，未覆盖。请另存。";return}
            if bytes != saved {try bytes.write(to:file,options:.atomic);saved=bytes}
            problem=""
        }catch{problem="写入失败，请另存或复制手稿。"}
    }
    private static func read(_ file:URL)throws->Data {
        let meta=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard meta.isRegularFile==true,meta.isSymbolicLink==false,let size=meta.fileSize,size<=limit else{throw CocoaError(.fileReadUnsupportedScheme)}
        let bytes=try Data(contentsOf:file)
        guard bytes.count<=limit else{throw CocoaError(.fileReadTooLarge)}
        return bytes
    }
    // Never truncate an existing manuscript when creating a fresh copy.
    func attach(_ url:URL,create:Bool){
        guard let view,view.window != nil,!view.hasMarkedText(),file==nil || create else{return}
        do {
            let bytes:Data
            if create {
                bytes=Data(view.string.utf8)
                guard bytes.count<=Self.limit else{problem="超过 1 MiB，请缩短或复制手稿。";return}
                try bytes.write(to:url,options:.withoutOverwriting)
            }else{bytes=try Self.read(url)}
            guard let text=String(data:bytes,encoding:.utf8) else{throw CocoaError(.fileReadInapplicableStringEncoding)}
            if file==nil {view.string=text;view.undoManager?.removeAllActions(withTarget:view)}
            file=url;saved=bytes;length=text.count;problem="";notice=""
            view.isEditable=true;view.window?.makeFirstResponder(view)
        }catch{problem=create ? "新建失败，请换一个未使用的文件名。":"请选不超过 1 MiB 的 UTF-8 纯文本文件。"}
    }
    func choose(create:Bool){
        guard let window=view?.window else{return}
        let picker:NSSavePanel
        if create {picker=NSSavePanel();picker.nameFieldStringValue="手稿.txt";picker.prompt="存为新稿"}
        else {let open=NSOpenPanel();open.canChooseDirectories=false;open.prompt="打开并自动保存";picker=open}
        picker.allowedContentTypes=[.plainText]
        picker.message="只选你要编辑的本机纯文本文件。请先关闭其他编辑同一文件的窗口。"
        picker.beginSheetModal(for:window){[weak self] reply in
            if reply == .OK,let url=picker.url {self?.attach(url,create:create)}
        }
    }
    func canClose()->Bool {
        guard let view,file != nil,Data(view.string.utf8) != saved else{return true}
        let alert=NSAlert();alert.messageText="手稿还有没有存下的修改。"
        alert.addButton(withTitle:"继续写");alert.addButton(withTitle:"放弃修改并关闭")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

private struct Manuscript:NSViewRepresentable {
    let paper:WritingPaper
    func makeNSView(context:Context)->NSScrollView {
        let scroll=NSTextView.scrollableTextView()
        let v=scroll.documentView as! NSTextView
        scroll.drawsBackground=false;scroll.hasHorizontalScroller=false;scroll.autohidesScrollers=true
        v.drawsBackground=false;v.isRichText=false;v.isEditable=false;v.allowsUndo=true
        v.isAutomaticQuoteSubstitutionEnabled=false;v.isAutomaticSpellingCorrectionEnabled=false
        v.textContainerInset=NSSize(width:0,height:8)
        v.font=NSFont(name:"Songti SC",size:21) ?? NSFont.systemFont(ofSize:21)
        v.textColor=NSColor(ink)
        let style=NSMutableParagraphStyle();style.lineSpacing=9;v.defaultParagraphStyle=style
        v.delegate=paper;paper.view=v
        return scroll
    }
    func updateNSView(_ view:NSScrollView,context:Context){} // Stream updates never replace text or selection.
}

struct WritingView:View {
    @ObservedObject var client:ProjectClient
    @ObservedObject var paper:WritingPaper
    private let green=Color(red:0.13,green:0.37,blue:0.32)
    var body:some View {
        HStack(spacing:0){
            VStack(alignment:.leading,spacing:16){
                HStack{
                    Label("同写",systemImage:"book.pages").font(.title2.bold()).foregroundStyle(green)
                    Spacer()
                    if let file=paper.file {
                        Text(verbatim:file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button("另存新稿…"){paper.choose(create:true)}
                    }
                }
                Divider()
                ZStack{
                    Manuscript(paper:paper)
                    if paper.file==nil {
                        VStack(spacing:18){
                            Text("从一页手稿开始").font(.system(size:24,design:.serif))
                            HStack{
                                Button("新建手稿…"){paper.choose(create:true)}.buttonStyle(.borderedProminent)
                                Button("打开手稿…"){paper.choose(create:false)}
                            }
                            Text("本机 .txt · 编辑时自动保存\n请先关闭编辑同一手稿的其他窗口。")
                                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                if !paper.problem.isEmpty {Text(verbatim:paper.problem).foregroundStyle(.red)}
                HStack{
                    Text("\(paper.length) 字").monospacedDigit()
                    Spacer()
                    if paper.file != nil && paper.problem.isEmpty {Text("本机自动保存")}
                    if let f=client.frame,f.page==paper.page {
                        Button("引用选段"){client.quote(paper,at:f)}
                            .disabled(!paper.selected || client.editor.busy || client.editor.conflict || f.input==nil || f.restriction != nil)
                    }
                }.foregroundStyle(green)
                Text(paper.notice.isEmpty ? "引用会把选段放进项目草稿。没选文字时不会附上全文。":paper.notice)
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(26).frame(minWidth:360,maxWidth:.infinity,maxHeight:.infinity)
                .background(Color(red:0.98,green:0.974,blue:0.95))
            Divider()
            VStack(alignment:.leading,spacing:12){
                if let f=client.frame,f.page==paper.page {
                    HStack{
                        Label("页边",systemImage:"pencil.line").font(.headline).foregroundStyle(green)
                        Text(verbatim:f.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        BrowseButton(client:client)
                        Button("项目对话"){client.showProject()}
                    }
                    Text(verbatim:f.destination+" · v\(f.source)").font(.callout).foregroundStyle(.secondary)
                    Divider()
                    ProjectConversation(f:f)
                    ProjectComposer(client:client,frame:f,writing:true)
                }else{Text("项目已切换，请关闭同写并重新打开。")}
            }.padding(20).frame(minWidth:385,maxWidth:.infinity,maxHeight:.infinity)
                .background(Color(red:0.92,green:0.95,blue:0.93))
        }.frame(minWidth:810,minHeight:530).foregroundStyle(ink).tint(green).preferredColorScheme(.light)
    }
}
