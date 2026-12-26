import Foundation

// Version metadata remains available for targeting, including old candidates.
// Journal blocks, images and tool details belong to the requested page only.
enum ProjectHistory {
    static let size=24
    static func read(_ url:URL,versions:ArraySlice<Version>,showAccess:Bool,job:ProjectJob)throws->[Line] {
        var history=[Line]()
        for version in versions {
            try job.check()
            let n=version.id,state=version.state
            let folder=url.appendingPathComponent("versions/\(n)")
            func record(_ name:String)->Object {
                (try? object(Data(contentsOf:folder.appendingPathComponent(name)))) ?? [:]
            }
            let request=record("request.json"),receipt=record("receipt.json")
            var source=Excerpt.decode((request["request"] as? Object)?["reference"])
            var requests=[Line]()
            var loggedAnswer:String?
            try blocks(folder.appendingPathComponent("history.jsonl"),job:job,optional:true){block in
                for item in block {
                    let parts=item["content"] as? [Object]
                    guard let content=item["content"] as? String ?? parts?.first?["text"] as? String else{continue}
                    switch item["role"] as? String {
                    case "user":
                        var line=Line.speech(.user,content);line.turn=n
                        if let data=parts?.last?["image_url"] as? Object,let address=data["url"] as? String,
                           let image=Data(base64Encoded:String(address.dropFirst("data:image/png;base64,".count))){
                            line.imageData=image
                        }
                        line.citation=source
                        source=nil
                        history.append(line)
                    case "assistant":
                        if !content.isEmpty {
                            var reply=Line.speech(item["tool_calls"]==nil ? .answer:.preface,content);reply.turn=n;history.append(reply)
                            if item["tool_calls"]==nil {loggedAnswer=content}
                        }
                        if let calls=item["tool_calls"] as? [Object]{
                            history += Line.actions(calls.compactMap{$0["function"] as? Object})
                        }
                    case "tool":
                        history.append(Line.resultLine(content,version:n))
                        if showAccess,let notice=Line.accessNotice(content,turn:n,recipient:version.requester,permission:version.permission){
                            requests.append(notice)
                        }
                        let result=(try? object(Data(content.utf8)))?["result"] as? Object
                        if let data=result?["service_proposal"] as? Object,let external=ServiceSuggestion(data){
                            var line=Line("外部接口建议",external.name+" · "+external.method+" "+external.url)
                            line.external=external
                            history.append(line)
                        }
                        if let suggestion=result?["suggestion"] as? Object,
                           let data=try? encoded(suggestion),let proposed=try? JSONDecoder().decode(JobOffer.self,from:data){
                            var line=Line("托付建议",proposed.body)
                            line.suggestion=proposed
                            history.append(line)
                        }
                        if let proposal=result?["proposal"] as? Object {
                            history.append(Line("接入建议",proposal["alias"] as? String ?? "",proposal))
                        }
                    default:break
                    }
                }
            }
            // A completed reply may survive a truncated last history block.
            if let answer=receipt["answer"] as? String,!answer.isEmpty,answer != loggedAnswer,
               ["conversation","review","returned"].contains(state) {
                var reply=Line.speech(.answer,answer);reply.turn=n;history.append(reply)
            }
            if receipt["stop"] is String {
                history.append(.stopped(receipt,version:n))
            }
            if state=="review"{
                let result=try version.detailed(job)
                var line=Line.speech(.candidate,"v"+String(n)+" · 基于 v"+String(result.inputVersion)+" · "+String(result.changes.count)+" 处变化")
                line.result=result
                history.append(line)
            }
            // Keep the reason next to the delivered candidate, even on replay.
            history.append(contentsOf:requests)
            if state=="restored",let from=receipt["from"] as? Int{
                history.append(Line("版本记录","已将 v"+String(from)+" 保存为当前稿 v"+String(n)))
            }
            if let item=Excerpt.decode((request["request"] as? Object)?["excerpt"]), state=="edited"{
                var saved=Line("我已取用","从 "+item.name+" · v"+String(item.version)+" 取用一段，保存为 v"+String(n))
                saved.citation=item
                history.append(saved)
            }
            if state=="interrupted"{history.append(Line.speech(.interrupted,"v\(n) 没有完成回执。重试前请先核对已发生的操作。"))}
        }
        return history
    }
    // Split at byte boundaries before decoding. A torn last record cannot
    // invalidate earlier blocks, even if it ends inside a UTF-8 scalar.
    static func blocks(_ url:URL,job:ProjectJob,optional:Bool=false,consume:([Object])->Void)throws {
        let file:FileHandle
        do{file=try FileHandle(forReadingFrom:url)}catch{if optional{return};throw error}
        defer{try? file.close()}
        var buffer=Data()
        func emit(){
            autoreleasepool {
                if let event=try? object(buffer),let block=event["block"] as? [Object]{consume(block)}
            }
            buffer.removeAll(keepingCapacity:true)
        }
        while true {
            try job.check()
            guard let data=try file.read(upToCount:65536),!data.isEmpty else{break}
            var start=data.startIndex
            for end in data.indices where data[end]==10 {
                try job.check()
                buffer.append(data[start..<end]);emit();start=end+1
            }
            buffer.append(data[start...])
        }
        if !buffer.isEmpty {emit()}
    }
}

struct ProjectOutput:Hashable,Sendable {
    let version:Int
    let id:Int
    let bytes:Int
    func chunk(from url:URL,at offset:Int)throws->Data {
        let attrs=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,attrs.fileSize==bytes,
              offset>=0,offset<bytes else{throw Problem("原输出不可用。")}
        let file=try FileHandle(forReadingFrom:url)
        defer{try? file.close()}
        try file.seek(toOffset:UInt64(offset))
        let count=min(32768,bytes-offset)
        guard let data=try file.read(upToCount:count),data.count==count else{throw Problem("原输出不完整。")}
        return data
    }
}
