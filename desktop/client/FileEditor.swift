import SwiftUI

// One immutable snapshot in flight. A reply never replaces newer keystrokes.
@MainActor final class FileEditor:NSObject,ObservableObject,NSTextViewDelegate {
    let page:DraftPage
    let title:String
    @Published private(set) var value:DraftBody
    @Published private(set) var revision:UUID?
    @Published private(set) var saving=false
    @Published private(set) var failed=false
    @Published private(set) var dirty=false
    @Published private(set) var deleting=false
    weak var view:NSTextView?
    private var first:ContinuousClock.Instant?
    private var last:ContinuousClock.Instant?
    private var ready=false
    init(_ page:DraftPage,_ title:String){
        self.page=page;self.title=title;value=page.body;revision=page.revision
    }
    var settled:Bool {!dirty && !saving && !deleting && view?.hasMarkedText() != true}
    var status:String {
        if view?.hasMarkedText()==true{return "正在输入 · 尚未保存"}
        if failed{return "未保存 · 请复制备用，重新核对草稿"}
        if !value.valid{return "超出 256 KiB 或含无效字符 · 未保存"}
        if saving{return "正在保存草稿…"}
        if dirty{return "尚未保存"}
        return revision==nil ? "本机自动保存 · 不提交":"草稿已保存 · 可以换界面"
    }
    func request()->DraftRequest? {
        guard !saving,!failed else{return nil}
        if !deleting {
            guard dirty,value.valid,view?.hasMarkedText() != true,let first,let last,
                  last.duration(to:.now) >= .milliseconds(350) || first.duration(to:.now) >= .seconds(2) else{return nil}
        }
        saving=true;first=nil;last=nil
        return DraftRequest(ticket:page.ticket,revision:revision,body:deleting ? nil:value)
    }
    func discard(){if !saving {deleting=true;failed=false;view?.isEditable=false}}
    func receive(_ reply:DraftReply){
        saving=false
        if !reply.success {failed=true;deleting=false;view?.isEditable=true;return}
        revision=reply.revision;dirty=first != nil
    }
    func attach(_ scroll:NSScrollView){
        let v=scroll.documentView as! NSTextView
        ready=false;view=v
        v.isRichText=false;v.allowsUndo=true;v.usesFindPanel=true
        v.isAutomaticQuoteSubstitutionEnabled=false;v.isAutomaticSpellingCorrectionEnabled=false
        v.font = .monospacedSystemFont(ofSize:14,weight:.regular)
        v.textContainerInset=NSSize(width:6,height:8)
        v.string=value.text
        v.setSelectedRange(NSRange(location:value.start,length:value.length))
        v.delegate=self
        DispatchQueue.main.async { [weak self,weak scroll] in
            guard let self,let scroll,let v=self.view,v===scroll.documentView else{return}
            if let container=v.textContainer {v.layoutManager?.ensureLayout(for:container)}
            let clip=scroll.contentView
            clip.scroll(to:NSPoint(x:0,y:self.value.scroll*max(0,v.frame.height-clip.bounds.height)))
            scroll.reflectScrolledClipView(clip)
            clip.postsBoundsChangedNotifications=true
            NotificationCenter.default.addObserver(self,selector:#selector(self.changed),name:NSView.boundsDidChangeNotification,object:clip)
            self.ready=true
            if !v.string.utf8.elementsEqual(self.value.text.utf8){self.changed()}
        }
    }
    func textDidChange(_ notification:Notification){changed()}
    func textViewDidChangeSelection(_ notification:Notification){changed()}
    @objc private func changed(){
        guard ready,!deleting,let v=view,!v.hasMarkedText(),let clip=v.enclosingScrollView?.contentView else{return}
        let range=v.selectedRange(),height=v.frame.height-clip.bounds.height
        let next=DraftBody(text:v.string,start:range.location,length:range.length,scroll:height>0 ? min(1,max(0,clip.bounds.minY/height)):0)
        if next.start==value.start,next.length==value.length,next.scroll==value.scroll,next.text.utf8.elementsEqual(value.text.utf8){return}
        value=next;dirty=true;last = .now
        if first==nil {first=last}
    }
}
private struct DraftText:NSViewRepresentable {
    let editor:FileEditor
    func makeNSView(context:Context)->NSScrollView {
        let scroll=NSTextView.scrollableTextView();editor.attach(scroll);return scroll
    }
    func updateNSView(_ scroll:NSScrollView,context:Context){
        (scroll.documentView as? NSTextView)?.isEditable=context.environment.isEnabled && !editor.deleting
    }
}
struct FileEditorView:View {
    @ObservedObject var client:ProjectClient
    @ObservedObject var file:FileEditor
    @ViewState private var discard=false
    @ViewState private var leave=false
    var body:some View {
        let p=file.page
        Text(verbatim:file.title).lineLimit(1).truncationMode(.middle)
        if p.conflict {
            Text(p.live==nil ? "当前文件已移除或无法编辑。草稿仍可保留或复制。":"草稿基于 v\(p.base)，当前稿 v\(p.current)。请对照右侧内容，手动合并到左侧；提交会替换整个文件。")
                .foregroundStyle(.orange)
        }
        HStack {
            DraftText(editor:file).disabled(client.fetching)
            if p.conflict,let live=p.live {
                ScrollView {SelectableText(live,font:.monospacedSystemFont(ofSize:14,weight:.regular)).frame(maxWidth:.infinity,alignment:.leading)}.frame(width:290)
            }
        }
        HStack {
            Text(file.status).foregroundStyle(file.failed || !file.value.valid ? Color.red:Color.secondary)
            Spacer();Text("\(file.value.text.utf8.count) / 262144 字节").monospacedDigit()
        }.font(.callout)
        HStack {
            Button("删除草稿…"){discard=true}.disabled(file.saving || file.deleting)
                .alert("删除这份本机草稿和未保存的编辑？当前稿不变。",isPresented:$discard){
                    Button("继续编辑",role:.cancel){};Button("删除",role:.destructive){file.discard()}
                }
            if (file.failed || !file.value.valid) && !file.saving && !file.deleting {
                Button("放弃未保存部分…"){leave=true}.alert("只保留宿主已保存的内容？",isPresented:$leave){
                    Button("取消",role:.cancel){};Button("离开",role:.destructive){client.leaveFile()}
                }
            }
            Spacer()
            Button("返回目录"){client.leaveFile()}.disabled(!file.settled)
            if let action=client.reading?.action,client.reading?.draft?.ticket==p.ticket,let live=p.live {
                Button(p.conflict ? "替换当前文件…":"提交修改…"){client.submit(action.ticket)}
                    .disabled(!file.settled || file.failed || file.revision==nil || file.value.text.utf8.elementsEqual(live.utf8))
            }else if p.live != nil {Text("请返回目录重新核对").foregroundStyle(.orange)}
        }.disabled(client.fetching)
    }
}
