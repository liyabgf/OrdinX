import SwiftUI
import WebKit

struct Work:View {
    @EnvironmentObject var d:Desk
    @ViewState var confirm=false
    @ViewState private var requested:ProjectEditTarget?
    @StateObject var pageChoice=PageChoice()
    @ViewState var proposed:Excerpt?
    @ViewState private var opened:URL?
    private var paged:Bool {
        guard !d.binary,!d.dirty,d.current != opened else{return false}
        return d.text.utf8.count>ProjectTextPage.automaticLayout ||
            (d.compare && (d.previous?.utf8.count ?? 0)>ProjectTextPage.automaticLayout)
    }
    func keepWork(){
        let name=d.filename, version=d.selected, html=d.text, preview=d.preview
        let page=["html","htm"].contains(d.current?.pathExtension.lowercased() ?? "")
        guard let binding=d.binding,let item=d.version else{return}
        let stamp=d.editTarget,paired=(name as NSString).deletingPathExtension+".js"
        let hasScript=page && d.fileIndex.contains(paired)
        let from=d.heading+" · v"+String(version)+(d.dirty ? " · 手改稿":"")
        Task{
            do {
                let state=preview ? try await pageChoice.snapshot():nil
                guard stamp==d.editTarget else{throw Problem("文件已改变，请重新收藏")}
                let program=hasScript ? try await ProjectIO.run(ProjectIO.browsing){job in
                    try binding.checked(job){item.pairedScript(name)}
                }:nil
                guard stamp==d.editTarget else{return}
                d.proposeSave(Kept(kind:page ? .page:.text,title:name,body:html,origin:from,pageState:state,program:program))
            }catch{d.error=error.localizedDescription}
        }
    }
    func readPage(){
        let source=d.current,version=d.selected,name=d.filename
        Task{
            do{
                let value=try await pageChoice.read()
                if d.current==source && d.selected==version && d.preview{
                    proposed=d.preparePage(value,name:name,version:version)
                }
            }catch{d.error=error.localizedDescription}
        }
    }
    var body:some View{
        let target=d.editTarget
        VStack(spacing:0){
            HStack(spacing:10){
                Rectangle().fill(Color.teal).frame(width:22,height:2)
                Text("文件与产物").font(.title3.bold())
                if !paged && !d.filename.isEmpty && !d.binary && !d.temporary {
                    Button{keepWork()}label:{Label("收藏",systemImage:"bookmark")}.help("独立保存文件与页面状态")
                }
                Spacer()
                if d.browsing != nil {Button("取消读取"){d.cancelBrowse()}}
                if d.savingText {Text("保存中…")}
                if d.dirty {Text("未保存").foregroundStyle(.secondary)}
                Button{d.pane = .talk}label:{Label("收起",systemImage:"sidebar.right")}
                    .help("收起文件与产物，保留当前编辑位置")
            }.padding(.bottom,16)
            if d.pendingDraft {
                HStack{
                    Circle().fill(amber).frame(width:8,height:8)
                    Text("候选 · 当前稿 v\(d.base) 保持不变").font(.callout.weight(.medium))
                    Spacer()
                    Button("返回当前版"){d.browse(d.base)}.disabled(d.dirty || d.locked)
                }.padding(12).background(amber.opacity(0.14),in:RoundedRectangle(cornerRadius:12)).padding(.bottom,12)
            }
            VStack(spacing:0){
            HStack{
                Menu(d.filename.isEmpty ? "项目文件":d.filename){
                    ForEach(d.files,id:\.self){name in Button(name){d.browse(d.selected,name:name)}}
                }.disabled(d.busy || d.dirty || d.files.isEmpty).frame(maxWidth:280)
                Spacer()
                Menu(d.version?.title ?? "版本"){
                    ForEach(d.versions.filter{$0.state != "conversation"}){v in Button(v.title){d.browse(v.id)}}
                }.fixedSize().disabled(d.busy || d.dirty)
                if d.selected != d.base {
                    if !d.pendingDraft { Button("回到当前版"){d.browse(d.base)}.disabled(d.locked) }
                    if d.version?.isCandidate != true || d.pendingDraft{
                        Button(d.pendingDraft ? "采用整版":"恢复此版"){requested=target;confirm=true}.disabled(d.locked || d.dirty)
                    }
                }
            }.padding(14)
            Divider()
            if let latest=d.candidate,d.selected==d.base {
                HStack{
                    Circle().fill(amber).frame(width:7,height:7)
                    Text("候选 v\(latest.id) · 基于 v\(latest.parent)").font(.callout)
                    Spacer()
                    Button("只取一段"){d.reviewing=latest}
                    if !d.dirty && !d.locked { Button("查看候选"){d.browse(latest.id)} }
                }.padding(12).background(.orange.opacity(0.1))
            }
            if let version=d.version,!version.changes.isEmpty {
                HStack{
                    Menu("变更 · \(version.changes.count)"){
                        ForEach(version.changeNames,id:\.self){name in
                            let kind=version.changes[name] ?? ""
                            let label=["added":"新增","modified":"修改","removed":"删除"][kind] ?? ""
                            Button("\(label) · \(name)"){
                                d.browse(kind=="removed" ? version.parent:d.selected,name:name)
                            }.disabled(kind != "removed" && !d.fileIndex.contains(name))
                        }
                    }.fixedSize().disabled(d.busy || d.dirty)
                    Spacer()
                    if version.isCandidate {Button("依据与取用"){d.reviewing=version}}
                }.padding(.horizontal,14).padding(.vertical,6)
            }
            if d.filename.isEmpty{
                VStack(spacing:12){
                    Image(systemName:"doc.on.doc").font(.largeTitle).foregroundStyle(ink)
                    Text("把材料拖到这里").font(.title3)
                    Text("模型留下的文件也会出现在这里").foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }else if d.binary{
                if let data=d.picture,let picture=NSImage(data:data){
                    Image(nsImage:picture).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:.infinity).padding(16)
                    Button("把图片放入对话"){d.prepareImage(d.filename){data}}.disabled(d.locked)
                }else{Text("此文件不支持文本编辑，可另存副本。").frame(maxWidth:.infinity,maxHeight:.infinity)}
            }else if paged {
                ProjectTextPreview(text:d.text){opened=d.current}.id(d.current)
            }else if d.compare{
                HSplitView{
                    column("上一个版本",d.previous ?? "当时没有此文件")
                    column("所选版本",d.text)
                }
            }else if d.preview {
                Presentation(html:d.text,choice:pageChoice).id(d.current)
            }else{
                TextEditor(text:$d.text,selection:$d.selection).scrollContentBackground(.hidden).font(.system(size:16)).lineSpacing(6).padding(22)
                    .disabled((d.busy && !d.savingText) || (d.base != d.selected && !d.pendingDraft))
            }
            Divider()
            HStack{
                if !paged && !d.binary && !d.filename.isEmpty {
                    Button(d.compare ? "退出对照":"对照"){d.preview=false;d.compare.toggle()}.disabled(d.selected==0)
                    if ["htm","html"].contains(d.current?.pathExtension.lowercased() ?? ""){
                        Button(d.preview ? "源码":"预览"){d.compare=false;d.preview.toggle()}
                    }
                    if d.preview{Button("引用页面选择"){readPage()}.disabled(d.locked)}
                    if d.hasSelection && !d.compare && !d.preview {
                        Button("引用选段"){d.quoteSelection()}.disabled(d.locked).keyboardShortcut("j")
                    }
                    if d.pendingDraft && !d.dirty && d.hasSelection && !d.compare && !d.preview{
                        Button("选段追加到原文"){d.takeSelection()}
                    }
                    if d.dirty {
                        Button("放弃修改"){d.discardEdit()}.disabled(d.busy)
                        Button(d.pendingDraft ? "只保存此文件":"保存新版本"){d.saveFile(at:target)}.keyboardShortcut("s").buttonStyle(.borderedProminent).disabled(d.busy)
                    }
                }
                Spacer()
                Button("另存副本"){
                    let save=NSSavePanel()
                    guard let file=d.current else{return}
                    save.nameFieldStringValue=file.lastPathComponent
                    guard save.runModal() == .OK,let url=save.url else{return}
                    d.export(to:url,at:target)
                }.disabled(d.filename.isEmpty || d.locked)
            }.padding(14)
            }.silver(18)
        }.padding(20).background(GridPaper())
        .onChange(of:d.current){_,_ in opened=nil}
        .sheet(item:$proposed){item in
            VStack(alignment:.leading,spacing:14){
                Text("引用页面选择").font(.title2.bold())
                Text(item.name+" · v"+String(item.version)).foregroundStyle(.secondary)
                ScrollView{Text(item.text).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
                HStack{
                    Button("取消"){proposed=nil}.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("放进输入框"){d.acceptPage(item);proposed=nil}.buttonStyle(.borderedProminent)
                }
            }.padding(22).frame(width:500,height:320)
        }
        .confirmationDialog("将 v\(requested?.project.selected ?? d.selected) 复制为新版本？其他版本仍然保留。",isPresented:$confirm,titleVisibility:.visible,presenting:requested){item in
            Button(item.project.draft ? "采用整版":"恢复"){d.confirmVersion(item)}
        }
    }
    func column(_ label:String,_ value:String)->some View{
        ScrollView{VStack(alignment:.leading,spacing:12){Text(label).foregroundStyle(.secondary);Text(value).textSelection(.enabled)}.frame(maxWidth:.infinity,alignment:.leading).padding()}.frame(minWidth:180)
    }
}

// Don't hand megabytes to native text layout during automatic selection.
// Full editing, comparison and HTML preview always see the complete source.
struct ProjectTextPreview:View {
    let text:String
    let open:()->Void
    @ViewState private var number=0
    var body:some View {
        let page=ProjectTextPage(text,number:number)
        VStack(alignment:.leading,spacing:10){
            Text("大文件 · 分页预览").font(.headline)
            Text("完整打开后才能编辑、取用或对照。排版可能需要一些时间。").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("上一页"){number=page.number-1}.disabled(page.number==0)
                Text("\(page.number+1) / \(page.count)").monospacedDigit()
                Button("下一页"){number=page.number+1}.disabled(page.number+1==page.count)
                Spacer()
                Button("完整打开",action:open)
            }
            ScrollView{
                Text(verbatim:page.text).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }.id(page.number)
        }.padding(16).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}

// A project preview remains offline. Only a saved page can have a version-bound button target.
struct Presentation:NSViewRepresentable {
    var html:String
    let choice:PageChoice
    var saved:String?=nil
    var target:ButtonTarget?=nil
    func makeNSView(context:Context)->WKWebView{
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let bridge=target.map{ButtonBridge($0)}
        if let bridge{
            config.userContentController.addScriptMessageHandler(bridge,contentWorld:.defaultClient,name:"ordinxButton")
            config.userContentController.addUserScript(WKUserScript(source:ButtonBridge.script,injectionTime:.atDocumentStart,forMainFrameOnly:true,in:.defaultClient))
        }
        let web=WKWebView(frame:.zero,configuration:config)
        bridge?.web=web
        web.navigationDelegate=context.coordinator
        choice.web=web
        let policy="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'none'; base-uri 'none'; frame-src 'none'"
        web.loadHTMLString("<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"+html,baseURL:nil)
        return web
    }
    func makeCoordinator()->Block{Block(choice,saved)}
    @MainActor final class Block:NSObject,WKNavigationDelegate{
        let choice:PageChoice
        let saved:String?
        init(_ choice:PageChoice,_ saved:String?){self.choice=choice;self.saved=saved}
        func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){
            guard let saved,choice.web===webView else{return}
            Task{
                do{try await choice.restore(saved)}
                catch{choice.failure=error.localizedDescription}
            }
        }
        func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
            decisionHandler(action.request.url?.absoluteString=="about:blank" ? .allow:.cancel)
        }
    }
    func updateNSView(_ view:WKWebView,context:Context){}
}

struct CandidateReader:View{
    @EnvironmentObject var d:Desk
    let version:Version
    @ViewState private var file=""
    @ViewState private var bodyText=""
    @ViewState private var range=NSRange(location:0,length:0)
    @ViewState private var unavailable=false
    @ViewState private var opened=false
    private var excerpt:Excerpt?{
        guard range.length>0,let r=Range(range,in:bodyText) else{return nil}
        return Excerpt(name:file,version:version.id,text:String(bodyText[r]),offset:range.location)
    }
    private func choose(_ name:String){
        guard file != name else{return}
        file=name;range=NSRange(location:0,length:0)
        opened=false;unavailable=true;bodyText="正在读取…"
    }
    @MainActor private func load(_ name:String)async {
        guard !name.isEmpty,let binding=d.binding else{return}
        let item=version
        do {
            let value=try await ProjectIO.run(ProjectIO.browsing){try binding.document(item,name:name,job:$0)}
            guard !Task.isCancelled,file==name,d.loadedLocation==binding.location else{return}
            range=NSRange(location:0,length:0)
            unavailable=value.binary
            bodyText=unavailable ? "请从版本菜单打开此文件。":value.contents
        }catch{if !Task.isCancelled,file==name{bodyText=error.localizedDescription}}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            HStack{
                Text("从候选 v\(version.id) 取用").font(.title2.bold())
                Spacer()
                Menu(file.isEmpty ? "文件":file){
                    ForEach(version.changedFiles,id:\.self){name in Button(name){choose(name)}}
                }.frame(maxWidth:250)
            }
            HStack{
                Text("来源 v\(version.inputVersion) · 当前稿 v\(d.base)")
                Spacer()
                if let model=version.model{Text(model).lineLimit(1)}
            }.foregroundStyle(.secondary)
            if let goal=version.goal {
                DisclosureGroup("原始要求与变更"){
                    ScrollView{
                        LazyVStack(alignment:.leading,spacing:6){
                            Text(goal).textSelection(.enabled)
                            ForEach(version.changeNames,id:\.self){key in
                                let kind=["modified":"修改","added":"新增","removed":"删除"][version.changes[key] ?? ""] ?? "变更"
                                Text(kind+" · "+key)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxHeight:110)
                }
            }
            if version.parent != d.base{
                Text("当前稿已更新。可选段取用，不能直接覆盖当前稿。").foregroundStyle(.secondary)
            }
            if !opened && bodyText.utf8.count>ProjectTextPage.automaticLayout {
                ProjectTextPreview(text:bodyText){opened=true}.id(file)
            }else{SelectionReader(value:bodyText,range:$range).id(file)}
            HStack{
                Button("关闭"){d.reviewing=nil}.keyboardShortcut(.cancelAction)
                Spacer()
                Button("放进对话"){
                    if let excerpt{d.citation=excerpt;d.reviewing=nil;d.pane = .split;d.scheduleRemember()}
                }.disabled(excerpt==nil || unavailable || d.locked)
                Button(d.hasSelection ? "替换原稿选区":"追加到当前稿"){
                    if let excerpt{d.insert(excerpt)}
                }.buttonStyle(.borderedProminent).disabled(excerpt==nil || unavailable || d.selected != d.base || d.binary || d.filename.isEmpty || d.busy)
            }
        }.padding(24).frame(width:620,height:510)
        .task(id:file){await load(file)}
        .onAppear{if let first=version.changedFiles.first{choose(version.changedFiles.contains(d.filename) ? d.filename:first)}else{bodyText="没有可提取的文本，请从版本菜单查看差异。"}}
    }
}
struct SelectionReader:NSViewRepresentable {
    let value:String
    @Binding var range:NSRange
    func makeCoordinator()->Delegate{Delegate($range)}
    func makeNSView(context:Context)->NSScrollView{
        let scroll=NSTextView.scrollableTextView()
        let text=scroll.documentView as! NSTextView
        text.isEditable=false;text.isSelectable=true;text.isRichText=false
        text.font = .systemFont(ofSize:16);text.textContainerInset=NSSize(width:12,height:12)
        text.string=value;text.delegate=context.coordinator
        return scroll
    }
    func updateNSView(_ view:NSScrollView,context:Context){
        if let text=view.documentView as? NSTextView,text.string != value{text.string=value}
    }
    final class Delegate:NSObject,NSTextViewDelegate{
        let range:Binding<NSRange>
        init(_ range:Binding<NSRange>){self.range=range}
        func textViewDidChangeSelection(_ note:Notification){
            if let text=note.object as? NSTextView {range.wrappedValue=text.selectedRange()}
        }
    }
}

// Pull a visible choice only in response to a native button. No page-to-host
// command channel. Execute in an isolated JS world and return plain text.
@MainActor final class PageChoice:ObservableObject {
    weak var web:WKWebView?
    @Published var failure:String?
    static let script = #"""
    (() => {
      const selected = window.getSelection().toString().trim();
      if (selected) return selected;
      const shown = e => e && !e.closest('[hidden],[inert],[aria-hidden="true"]') &&
        e.checkVisibility({opacityProperty:true,visibilityProperty:true});
      const items = [];
      for (const e of document.querySelectorAll('input:checked,select,[aria-selected="true"],[aria-checked="true"],[aria-pressed="true"]')) {
        if (!shown(e)) continue;
        if (e.tagName === 'SELECT') {
          for (const opt of e.selectedOptions) items.push(opt.label);
        } else {
          const label = e.labels?.length ? Array.from(e.labels).filter(shown).map(l=>l.innerText.trim()).join(' ') :
            e.innerText?.trim() || e.getAttribute('aria-label');
          if(label) items.push(label);
        }
      }
      return items.join('\n');
    })()
    """#
    func read()async throws->String{
        guard let web else{throw Problem("请先打开预览")}
        let raw=try await web.evaluateJavaScript(Self.script,in:nil,contentWorld:.defaultClient)
        guard let text=raw as? String,!text.isEmpty else{
            throw Problem("没有读到选项。可在页面上选中文字再引用，或粘贴截图。")
        }
        return text
    }
}
