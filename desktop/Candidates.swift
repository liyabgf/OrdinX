import SwiftUI
import WebKit

@MainActor extension Desk{
    var candidate:Version? {versions.first{$0.isCandidate && ($0.id>base || $0.id==latestDelivery)}}
    func openResult(_ version:Version) {
        if dirty || base != version.parent || locked {
            reviewing=version
        }else{
            browse(version.id,reveal:true)
        }
    }
    func insert(_ source:Excerpt){
        guard !busy,!binary,!filename.isEmpty,selected==base else{
            error="请先打开当前稿中的文本文件";return
        }
        if case .selection(let range)=selection?.indices,!range.isEmpty{
            text.replaceSubrange(range,with:source.text)
        }else{
            text+=(text.isEmpty || text.hasSuffix("\n") ? "":"\n")+source.text
        }
        picked=source
        selection=nil;preview=false;compare=false;pane = .split;reviewing=nil
    }
}

