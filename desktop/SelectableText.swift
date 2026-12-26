import AppKit
import SwiftUI

struct SelectableText:NSViewRepresentable {
    let value:NSAttributedString
    let baseFont:NSFont

    init(_ text:String,font:NSFont=NSFont.systemFont(ofSize:15),lineSpacing:CGFloat=4){
        baseFont=font
        let paragraph=NSMutableParagraphStyle();paragraph.lineSpacing=lineSpacing
        value=NSAttributedString(string:text,attributes:[.font:font,.foregroundColor:NSColor(ink),.paragraphStyle:paragraph])
    }

    init(_ text:AttributedString,font:NSFont=NSFont.systemFont(ofSize:15),lineSpacing:CGFloat=4){
        baseFont=font
        let source=String(text.characters)
        let paragraph=NSMutableParagraphStyle();paragraph.lineSpacing=lineSpacing
        let result=NSMutableAttributedString(string:source,attributes:[.font:font,.foregroundColor:NSColor(ink),.paragraphStyle:paragraph])
        for run in text.runs {
            guard let range=Range(run.range,in:source) else{continue}
            let nsRange=NSRange(range,in:source)
            let flags=run.inlinePresentationIntent ?? []
            if flags.contains(.stronglyEmphasized){
                result.addAttribute(.font,value:NSFont.systemFont(ofSize:font.pointSize,weight:.semibold),range:nsRange)
            }else if flags.contains(.emphasized){
                result.addAttribute(.font,value:NSFontManager.shared.convert(font,toHaveTrait:.italicFontMask),range:nsRange)
            }
            if flags.contains(.code){
                result.addAttribute(.font,value:NSFont.monospacedSystemFont(ofSize:font.pointSize,weight:.regular),range:nsRange)
                result.addAttribute(.backgroundColor,value:NSColor(mist),range:nsRange)
            }
            if let link=run.link {result.addAttribute(.link,value:link,range:nsRange)}
        }
        value=result
    }

    func makeNSView(context:Context)->NSTextView {
        let view=NSTextView(frame:.zero)
        view.isEditable=false
        view.isSelectable=true
        view.isRichText=true
        view.drawsBackground=false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding=0
        view.textContainer?.widthTracksTextView=true
        view.isVerticallyResizable=false
        view.isHorizontallyResizable=false
        view.maxSize=NSSize(width:100_000,height:CGFloat.greatestFiniteMagnitude)
        view.minSize=NSSize(width:0,height:0)
        view.textStorage?.setAttributedString(value)
        return view
    }

    func updateNSView(_ view:NSTextView,context:Context){
        guard !view.attributedString().isEqual(to:value) else{return}
        let selection=view.selectedRange()
        if let storage=view.textStorage, value.length>storage.length,
           value.attributedSubstring(from:NSRange(location:0,length:storage.length)).isEqual(to:storage) {
            storage.append(value.attributedSubstring(from:NSRange(location:storage.length,length:value.length-storage.length)))
        }else{
            view.textStorage?.setAttributedString(value)
        }
        if selection.length>0,NSMaxRange(selection)<=value.length {
            view.setSelectedRange(selection)
        }
    }

    func sizeThatFits(_ proposal:ProposedViewSize,nsView:NSTextView,context:Context)->CGSize?{
        guard let container=nsView.textContainer,let layout=nsView.layoutManager else{return nil}
        // A horizontal scroller proposes no width. A new NSTextView has zero bounds.
        let width:CGFloat
        if let proposed=proposal.width,proposed.isFinite {
            width=max(1,proposed)
        }else{
            width=max(1,ceil(value.size().width)+2)
        }
        container.containerSize=NSSize(width:width,height:CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for:container)
        let height=max(baseFont.ascender-baseFont.descender,layout.usedRect(for:container).height)
        return CGSize(width:width,height:ceil(height))
    }
}

struct CopyTextButton:View {
    let text:String
    var body:some View{
        Button{
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text,forType:.string)
        }label:{Label("复制",systemImage:"doc.on.doc")}
            .buttonStyle(.plain).font(.caption).help("复制这句话")
    }
}
