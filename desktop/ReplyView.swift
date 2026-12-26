import SwiftUI

// Only the presentation copy is parsed. Logs, copy-source and saved documents
// keep the exact model response.
struct ReplyDocument:Sendable {
    struct Block:Identifiable,Sendable {
        let id:Int
        var type="paragraph"
        var level=0
        var label=""
        var text=AttributedString()
        var table=[[AttributedString]]()
        var visible:String {
            if table.isEmpty{return label+String(text.characters)}
            return table.map{$0.map{String($0.characters)}.joined(separator:"\t")}.joined(separator:"\n")
        }
    }
    var blocks=[Block]()
    var bold=0
    var links=0
    init(_ source:String){
        // A punctuation boundary outside strong spans prevents CJK quote and
        // full-stop delimiters from being interpreted as intraword punctuation.
        let boundary=source.contains("⁂") ? "⁂"+UUID().uuidString+"⁂":"⁂"
        let escaped=source.replacingOccurrences(of:#"(?<![\\*])\*\*(?![\s*])[^*\n]+?(?<!\s)\*\*(?!\*)"#,
                                               with:boundary+"$0"+boundary,options:.regularExpression)
        guard let parsed=try? AttributedString(markdown:escaped) else{
            blocks=[Block(id:0,text:AttributedString(source))];return
        }
        var priorList:Int?
        for run in parsed.runs {
            let intents=run.presentationIntent?.components ?? []
            let flags=run.inlinePresentationIntent ?? []
            var raw=String(parsed[run.range].characters).replacingOccurrences(of:boundary,with:"")
            if flags.contains(.softBreak) || flags.contains(.lineBreak){raw="\n"}
            var part=AttributedString(raw)
            if flags.contains(.stronglyEmphasized){bold+=1}
            part.inlinePresentationIntent=flags
            if flags.contains(.code){
                part.font=Font.system(.body,design:.monospaced)
                part.backgroundColor=mist
            }
            if let link=run.link,["http","https"].contains(link.scheme?.lowercased() ?? ""),
               let literal=URL(string:link.absoluteString.replacingOccurrences(of:boundary,with:"")){
                part.link=literal;links+=1
            }
            var type="paragraph",label=""
            var level=0,row=0,col=0,id=intents.first?.identity ?? 0
            var list:Int?,ordinal:Int?
            for intent in intents {
                switch intent.kind {
                case .header(let n): type="heading";level=n
                case .codeBlock: type="code"
                case .blockQuote: if type=="paragraph"{type="quote"}
                case .listItem(let n):
                    if list==nil {list=intent.identity;ordinal=n}
                    level+=1
                case .unorderedList,.orderedList:
                    if ordinal != nil && label.isEmpty {
                        if case .orderedList=intent.kind{label=String(ordinal!)+". "}
                        else{label="• "}
                    }
                case .table: id=intent.identity;type="table"
                case .tableCell(let n):col=n
                case .tableRow(let n):row=n
                default: break
                }
            }
            if blocks.last?.id != id {
                if list != nil && list==priorList {label=""}
                priorList=list
                blocks.append(Block(id:id,type:type,level:level,label:label))
            }
            let i=blocks.count-1
            if type=="table"{
                while blocks[i].table.count<=row {blocks[i].table.append([])}
                while blocks[i].table[row].count<=col {blocks[i].table[row].append(AttributedString())}
                blocks[i].table[row][col].append(part)
            }else{blocks[i].text.append(part)}
        }
        if blocks.isEmpty && !source.isEmpty {blocks=[Block(id:0,text:AttributedString(source))]}
    }
}

struct ReplyView:View {
    let document:ReplyDocument
    init(_ text:String){document=ReplyDocument(text)}
    init(document:ReplyDocument){self.document=document}
    var body:some View{
        VStack(alignment:.leading,spacing:11){
            ForEach(document.blocks){b in
                ReplyBlock(block:b)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
        .fixedSize(horizontal:false,vertical:true)
    }
}

struct ReplyBlock:View{
    let block:ReplyDocument.Block
    var body:some View{
        let b=block
        switch b.type {
        case "heading":
            SelectableText(b.text,font:.systemFont(ofSize:b.level==1 ? 22:(b.level==2 ? 18:16),weight:.semibold))
                .padding(.top,6)
        case "quote":
            HStack(alignment:.top,spacing:10){
                Rectangle().fill(ink.opacity(0.35)).frame(width:3)
                SelectableText(b.text,font:.systemFont(ofSize:15),lineSpacing:4)
            }.fixedSize(horizontal:false,vertical:true)
        case "code":
            ScrollView(.horizontal){
                SelectableText(b.visible.hasSuffix("\n") ? String(b.visible.dropLast()):b.visible,font:.monospacedSystemFont(ofSize:14,weight:.regular))
                    .fixedSize(horizontal:true,vertical:false).padding(12)
            }.background(ink.opacity(0.055),in:RoundedRectangle(cornerRadius:9))
        case "table":
            ScrollView(.horizontal){
                Grid(alignment:.topLeading,horizontalSpacing:1,verticalSpacing:1){
                    ForEach(b.table.indices,id:\.self){r in
                        GridRow{
                            ForEach(b.table[r].indices,id:\.self){c in
                                SelectableText(b.table[r][c],font:.systemFont(ofSize:15,weight:r==0 ? .semibold:.regular))
                                    .frame(minWidth:64,idealWidth:160,maxWidth:265,alignment:.leading)
                                    .padding(8)
                            }
                        }.background(r==0 ? mist:Color.white.opacity(0.8))
                    }
                }.background(ink.opacity(0.09))
            }.clipShape(RoundedRectangle(cornerRadius:8))
        default:
            HStack(alignment:.firstTextBaseline,spacing:6){
                if !b.label.isEmpty {Text(b.label).foregroundStyle(.secondary)}
                SelectableText(b.text,font:.systemFont(ofSize:15),lineSpacing:4)
            }.padding(.leading,CGFloat(max(0,b.level-1))*15)
        }
    }
}

#if !PROJECT_CLIENT
@MainActor enum DisplayProbe {
    static let support=["标题","段落","粗体","斜体","引用","有序与无序列表","链接","代码","表格"]
    static func inspect(_ source:String,width:CGFloat,renderImage:Bool=false)throws->Object{
        guard !source.isEmpty,source.utf8.count<=128_000 else{throw Problem("请提供 1 到 128000 字节的排版片段")}
        let doc=ReplyDocument(source)
        let rendered=ReplyView(document:doc).frame(width:width,alignment:.leading).foregroundStyle(ink).background(.white).preferredColorScheme(.light)
        let view=NSHostingView(rootView:rendered)
        let size=view.fittingSize
        let rows=doc.blocks.map{block -> Object in
            var record:Object=["type":block.type,"visible":block.visible]
            if block.type=="table"{record["rows"]=block.table.count;record["columns"]=block.table.map(\.count).max() ?? 0}
            if block.type=="heading"{record["level"]=block.level}
            return record
        }
        var report:Object=["renderer":"OrdinX native ReplyView","scope":"offscreen layout of the supplied reply only",
                "width":Double(width),"height":Double(size.height),"bold_runs":doc.bold,"links":doc.links,"blocks":rows]
        if renderImage{
            guard size.height>0,size.height<=2400,width<=1600 else{throw Problem("预览图尺寸过大，请缩短内容或只查询排版信息")}
            view.frame=NSRect(origin:.zero,size:size)
            view.layoutSubtreeIfNeeded()
            guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{throw Problem("无法渲染预览")}
            view.cacheDisplay(in:view.bounds,to:bitmap)
            guard let png=bitmap.representation(using:.png,properties:[:]) else{throw Problem("无法生成图片")}
            report["previewPNG"]=png.base64EncodedString()
        }
        return report
    }
}
#endif
