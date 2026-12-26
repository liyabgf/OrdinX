import SwiftUI

struct BrowseButton:View {
    @ObservedObject var client:ProjectClient
    @ViewState private var presented=false
    var body:some View {
        Button("文件与版本"){
            guard let root=client.frame?.catalogue else{return}
            client.browsing=true;presented=true;client.inspect(root,at:root)
        }.disabled(client.browsing || client.frame?.catalogue==nil || !client.editor.canLeave || client.fetching)
        .help("打开已保存的项目快照。请先等任务和草稿保存结束。")
        .sheet(isPresented:$presented,onDismiss:{client.browsing=false}){BrowserSheet(client:client)}
    }
}

private struct BrowserSheet:View {
    @ObservedObject var client:ProjectClient
    @Environment(\.dismiss) private var dismiss
    @ViewState private var position=UUID()
    private func go(_ key:UUID){
        guard let root=client.frame?.catalogue else{return}
        position=UUID();client.inspect(key,at:root)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            HStack{
                Label("文件与版本",systemImage:"folder").font(.title3.bold())
                Text(verbatim:client.frame?.title ?? "").lineLimit(1)
                Spacer()
                if client.file==nil {Button("关闭"){dismiss()}.keyboardShortcut(.cancelAction)}
            }
            Text(verbatim:client.reviewed?.message ?? client.frame?.receipt.map{"最近操作："+$0} ?? "浏览不会改变当前稿。提交时请在 OrdinX 中确认，断线后在版本目录核对回执。")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            if let file=client.file {
                FileEditorView(client:client,file:file)
            }else if client.fetching {
                ProgressView("正在处理，请留意 OrdinX 的确认窗口…").frame(maxWidth:.infinity,maxHeight:.infinity)
            }else if let root=client.frame?.catalogue,client.editor.canLeave {
                HStack{
                    if let back=client.reading?.back {Button("返回"){go(back)}}
                    if let key=client.reading?.current {Button("当前稿"){go(key)}}
                    else {Button("版本目录"){go(root)}}
                    if let key=client.reading?.drafts {Button("文件草稿"){go(key)}}
                    if let key=client.reading?.candidate {Button("最近候选"){go(key)}}
                    Spacer()
                    Text(verbatim:client.reading?.note ?? "请重新载入目录").font(.caption)
                    if let key=client.reading?.previous {Button("上一页"){go(key)}}
                    if let key=client.reading?.next {Button("下一页"){go(key)}}
                }
                if let page=client.reading {
                    Text(verbatim:page.title).font(.headline).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    if let key=page.compare {Button("与当前稿对照…"){go(key)}}
                    if let draft=page.draft {
                        Button(draft.revision==nil ? "编辑当前稿…":draft.conflict ? "核对冲突草稿…":"继续编辑草稿…"){
                            client.file=FileEditor(draft,page.title)
                        }
                    }else if let action=page.action,!action.editing {
                        HStack {
                            Button(action.label){client.submit(action.ticket)}
                            Text("包含所有页和未预览的项目。点条目查看差异。").font(.caption)
                        }
                    }
                    ScrollView{
                        if let text=page.text {
                            SelectableText(text,font:.monospacedSystemFont(ofSize:14,weight:.regular))
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }else{
                            VStack(spacing:0){
                                ForEach(page.rows){row in
                                    Button{go(row.id)}label:{
                                        HStack{
                                            Text(verbatim:row.title).lineLimit(2).truncationMode(.middle)
                                            Spacer()
                                            Text(verbatim:row.detail).foregroundStyle(.secondary)
                                            if row.available {Image(systemName:"chevron.right").font(.caption)}
                                        }.padding(10).contentShape(Rectangle())
                                    }.buttonStyle(.plain).disabled(!row.available).help(row.title)
                                    Divider()
                                }
                            }
                        }
                    }.id(position)
                }else{Spacer()}
            }else{Text("现场已改变或正在工作，请稍后重新打开。");Spacer()}
        }.interactiveDismissDisabled(client.file != nil || client.fetching)
        .padding(22).frame(width:680,height:480).foregroundStyle(ink).background(.white).preferredColorScheme(.light)
    }
}
