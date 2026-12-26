import SwiftUI

struct PageEntry:Identifiable {
    let source:Version
    let title:String
    var version:Int{source.id}
    var id:String{"\(version)/\(title)"}
}
extension Desk {
    var hasPages:Bool {
        !pageNames.isEmpty || (candidate.map{$0.id != selected && !$0.pages.isEmpty} ?? false)
    }
    var availablePages:[PageEntry]{
        var pages=[PageEntry]()
        if let version {
            pages=pageNames.map{PageEntry(source:version,title:$0)}
        }
        if let candidate,candidate.id != selected {
            pages += candidate.pages.map{PageEntry(source:candidate,title:$0)}
        }
        return pages
    }
}

private struct LiveTail:View{
    @ObservedObject var stream:ReplyStream
    var body:some View{
        if !stream.text.isEmpty {
            VStack(alignment:.leading,spacing:8){
                SelectableText(stream.text)
                CopyTextButton(text:stream.text)
            }.frame(maxWidth:readableColumn,alignment:.leading).frame(maxWidth:.infinity)
        }
    }
}

// A long answer can contain hundreds of controls. Lay out blocks as independent
// rows so moving the viewport never has to build an entire answer at once.
struct HistoryRow:Identifiable,Sendable {
    enum Key:Hashable,Sendable {case message(UUID),heading(UUID),block(UUID,Int),controls(UUID)}
    enum Content:Sendable {case message(Line),heading,block(ReplyDocument.Block,Line),controls(Line)}
    let id:Key
    let content:Content
    static func make(_ lines:[Line],cache:inout [UUID:ReplyDocument],job:ProjectJob)throws->[Self]{
        var rows=[Self]()
        var next=[UUID:ReplyDocument]()
        for line in lines {
            try job.check()
            guard line.who=="OrdinX" else{
                rows.append(Self(id:.message(line.id),content:.message(line)))
                continue
            }
            rows.append(Self(id:.heading(line.id),content:.heading))
            let document=cache[line.id] ?? ReplyDocument(line.body)
            next[line.id]=document
            for (index,block) in document.blocks.enumerated(){
                rows.append(Self(id:.block(line.id,index),content:.block(block,line)))
            }
            rows.append(Self(id:.controls(line.id),content:.controls(line)))
        }
        cache=next
        return rows
    }
}

// Keep presentation types out of the project reader. Only Classic needs
// the Markdown blocks, and a slow parser must not occupy an I/O slot.
@MainActor private final class TranscriptCache:ObservableObject {
    weak var viewport:NSScrollView?
    private var documents=[UUID:ReplyDocument]()
    private var revision:UUID?
    @Published private(set) var rows=[HistoryRow]()
    func render(_ desk:Desk)async {
        let request=desk.transcriptRevision
        guard revision != request else{return}
        let stored=documents,messages=desk.messages
        do {
            let (fresh,cache)=try await ProjectIO.run(ProjectIO.rendering){job in
                var cache=stored
                let rows=try HistoryRow.make(Line.grouped(messages),cache:&cache,job:job)
                return (rows,cache)
            }
            guard !Task.isCancelled,desk.transcriptRevision==request else{return}
            revision=request;documents=cache;rows=fresh
        }catch is CancellationError {}catch{desk.error=error.localizedDescription}
    }
}
private struct Viewport: NSViewRepresentable {
    let cache:TranscriptCache
    final class Locator:NSView{
        weak var cache:TranscriptCache?
        override func viewDidMoveToWindow(){
            super.viewDidMoveToWindow()
            if let scroll=enclosingScrollView {cache?.viewport=scroll}
        }
    }
    func makeNSView(context:Context)->Locator{let v=Locator();v.cache=cache;return v}
    func updateNSView(_ view:Locator,context:Context){if let scroll=view.enclosingScrollView {cache.viewport=scroll}}
}
struct TranscriptScroll:View {
    @EnvironmentObject var d:Desk
    let stream:ReplyStream
    @StateObject private var cache=TranscriptCache()
    @ViewState private var following=true
    @ViewState private var manual=false
    @ViewState private var position=ScrollPosition(idType:String.self)
    @ViewState private var original:Line?

    private func latest(){
        following=true
        position.scrollTo(edge:.bottom)
    }
    var body:some View {
        ScrollView{
            LazyVStack(alignment:.leading,spacing:0){
                if d.historyStart>0 {
                    if d.historyJob != nil {Button("取消读取早期记录"){d.cancelHistory()}}
                    else {Button("查看更早记录 · v\(d.historyStart) 之前"){following=false;d.earlier()}}
                }
                if d.messages.isEmpty && d.historyStart==0 {
                    VStack(spacing:18){
                        Text(d.temporary ? "临时聊天":"想聊点什么？").font(.system(size:28,weight:.semibold))
                        Text(d.temporary ? "切换对话或正常退出时清除本机临时内容。":"直接开口，或者拖入一份材料。").foregroundStyle(.secondary)
                        if d.root==nil{
                            HStack(spacing:16){
                                Button(d.temporary ? "结束临时聊天":"临时聊天"){d.navigate{try await d.blank(!d.temporary)}}
                                Button("打开项目"){d.choose(create:false)}
                            }.controlSize(.large)
                        }
                    }.frame(maxWidth:.infinity).padding(.top,54)
                }
                ForEach(cache.rows){row in
                    VStack(alignment:.leading,spacing:0){
                        switch row.content {
                        case .message(let item):Transcript(line:item).padding(.top,16)
                        case .heading:ClassicHeading().padding(.top,16)
                        case .block(let block,let line):
                            ReplyBlock(block:block).padding(.top,11)
                                .contextMenu{
                                    Button("查看原文"){original=line}
                                    Button("复制原文"){NSPasteboard.general.clearContents();NSPasteboard.general.setString(line.body,forType:.string)}
                                }
                        case .controls(let item):ReplyActions(line:item).padding(.top,9)
                        }
                    }
                    .frame(maxWidth:readableColumn,alignment:.leading)
                    .frame(maxWidth:.infinity,alignment:.center)
                    .fixedSize(horizontal:false,vertical:true)
                }
                LiveTail(stream:stream).padding(.top,16)
                Color.clear.frame(height:12).id("end")
            }.padding(.horizontal,20).scrollTargetLayout().background(Viewport(cache:cache))
        }
        .sheet(item:$original){line in
            VStack(alignment:.leading){
                ScrollView{SelectableText(line.body).frame(maxWidth:.infinity,alignment:.leading)}
                HStack{CopyTextButton(text:line.body);Spacer();Button("关闭"){original=nil}.keyboardShortcut(.cancelAction)}
            }.padding(20).frame(width:640,height:480)
        }
        .task(id:d.transcriptRevision){await cache.render(d)}
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom,for:.initialOffset)
        .onGeometryChange(for:CGFloat.self){$0.size.width}action:{width in
            guard width>0 else{return}
            d.chatWidth=min(readableColumn,max(120,width-40));d.measuredWidth=true
        }
        // Re-estimating offscreen rows is not new content. Only the actual
        // end of the transcript, a live append or a user jump can move it.
        .onAppear{if following{latest()}}
        .onChange(of:cache.rows.last?.id){_,_ in
            if following && !manual {position.scrollTo(edge:.bottom)}
        }
        .onScrollGeometryChange(for:CGFloat.self){$0.contentSize.height-$0.containerSize.height}action:{_,_ in
            if following && !manual {position.scrollTo(edge:.bottom)}
        }
        .onReceive(NotificationCenter.default.publisher(for:NSScrollView.willStartLiveScrollNotification)){note in
            guard let target=note.object as? NSScrollView,target === cache.viewport else{return}
            following=false
            position=ScrollPosition(idType:String.self)
            manual=true
        }
        .onReceive(NotificationCenter.default.publisher(for:NSScrollView.didEndLiveScrollNotification)){note in
            guard let target=note.object as? NSScrollView,target === cache.viewport else{return}
            manual=false
            following=(target.documentView?.bounds.height ?? 0)-target.documentVisibleRect.maxY<=16
        }
        .onScrollPhaseChange{_,phase,context in
            if phase == .tracking || phase == .interacting {
                manual=true
                following=false
            }else if phase == .idle && manual {
                manual=false
                let g=context.geometry
                following=g.visibleRect.maxY>=g.contentSize.height-16
            }
        }
        #if PROBE
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("OrdinX.testLatest"),object:d.stream)){_ in latest()}
        #endif
        .overlay(alignment:.bottomTrailing){
            if !following && !manual {
                Button{latest()}label:{Label("回到最新",systemImage:"arrow.down")}
                    .buttonStyle(.bordered).padding(10)
            }
        }
    }
}

struct OutputReader:View {
    @EnvironmentObject var d:Desk
    let output:ProjectOutput
    @ViewState private var offset:Int?
    @ViewState private var bytes=Data()
    @ViewState private var failure:String?
    var body:some View {
        VStack(alignment:.leading){
            if !bytes.isEmpty {Text(verbatim:String(decoding:bytes,as:UTF8.self))}
            if let failure {Text(failure)}
            if offset != nil {Button("取消读取"){offset=nil}}
            else if output.bytes>bytes.count {
                Button(bytes.isEmpty ? "查看原输出（\(output.bytes) 字节）":"继续读取 · \(bytes.count)/\(output.bytes)"){offset=bytes.count}
            }
        }.task(id:offset){
            guard let start=offset else{return}
            failure=nil
            do {
                guard let binding=d.binding else{throw Problem("项目已切换。")}
                let item=output
                let data=try await ProjectIO.run(ProjectIO.browsing){try binding.read(item,at:start,job:$0)}
                try Task.checkCancellation()
                guard offset==start,d.loadedLocation==binding.location else{return}
                bytes.append(data)
            }catch is CancellationError {return}catch{failure=error.localizedDescription}
            offset=nil
        }
    }
}
