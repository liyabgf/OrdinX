import SwiftUI

// MainActor adapter for a single project session. Workers only receive values.
@MainActor extension Desk {
    var binding:ProjectBinding? {
        guard let root,let loadedLocation else{return nil}
        return ProjectBinding(root:root,location:loadedLocation)
    }
    func cancelBrowse(){
        guard let job=browsing else{return}
        job.cancel();browsing=nil;preparingImage=false
    }
    // Reserve synchronously in click order. A later edit, run, navigation,
    // or replacement request invalidates both results and diagnostics.
    func inspect<T:Sendable>(image:Bool=false,_ work:@escaping @Sendable (ProjectJob)throws->T,
                             apply:@escaping @MainActor (T)throws->Void){
        guard !busy,rooms==nil || rooms?.active===self else{return}
        cancelBrowse()
        let job=ProjectJob(),editor=editorRevision,page=rooms?.activation,location=loadedLocation,head=base
        preparingImage=image;browsing=job
        Task {
            defer{if browsing===job {browsing=nil;preparingImage=false}}
            let result:Result<T,Error>
            do{result = .success(try await ProjectIO.run(ProjectIO.browsing,job:job,work))}
            catch{result = .failure(error)}
            guard browsing===job,!busy,editorRevision==editor,page==rooms?.activation,
                  location==loadedLocation,head==base else{return}
            attempt{try apply(result.get())}
        }
    }
    func browse(_ number:Int,name:String?=nil,reveal:Bool=false,source:Excerpt?=nil){
        guard !dirty,let binding,let item=versions.first(where:{$0.id==number}) else{return}
        let request=ProjectBrowse(binding:binding,version:item,versions:versions,current:filename,name:name,
                                  known:number==selected && name != nil ? files:nil)
        inspect({try request.read($0)}){ [self] value in
            var highlight:TextSelection?
            if let source {
                let text=value.document.contents,len=source.text.utf16.count
                guard source.offset>=0,source.offset<=text.utf16.count,len<=text.utf16.count-source.offset,
                      let r=Range(NSRange(location:source.offset,length:len),in:text),String(text[r])==source.text else{
                    throw Problem("原文已有变化，请查看发送时的引用")
                }
                highlight=TextSelection(range:r)
            }
            if number==base && selected != base && version?.isCandidate==true {currentOnly=true}
            apply(value)
            if reveal {pane = .split}
            if let highlight {preview=false;selection=highlight}
            scheduleRemember()
        }
    }
    func discardEdit(){
        guard !busy else{return}
        cancelBrowse();selection=nil;picked=nil;text=original;compare=false
        preview=["htm","html"].contains((filename as NSString).pathExtension.lowercased())
    }
    func export(to url:URL,at target:ProjectEditTarget){
        guard !locked,target==editTarget,let binding,let item=version,!filename.isEmpty,
              rooms==nil || rooms?.active===self else{error="文件已改变，请核对后再导出。";return}
        let buffer=dirty ? text:nil,name=filename
        cancelBrowse()
        busy=true
        Task {
            defer{busy=false}
            do{try await binding.export(item,name:name,buffer:buffer,to:url)}
            catch{self.error=error.localizedDescription}
        }
    }
    func takeSelection(){
        guard !dirty,pendingDraft,let binding,case .selection(let range)=selection?.indices,!range.isEmpty,
              let old=versions.first(where:{$0.id==base}) else{return}
        let source=Excerpt(name:filename,version:selected,text:String(text[range]),offset:NSRange(range,in:text).location)
        inspect({try binding.appending(source,to:old,job:$0)}){ [self] combined in
            guard case .selection(let current)=selection?.indices,current==range else{return}
            selection=nil;text=combined;picked=source;compare=true
        }
    }
    func saveFile(at target:ProjectEditTarget?=nil){
        if let target,target != editTarget {error="稿件已改变，请核对后再保存。";return}
        guard dirty,!binary,!filename.isEmpty,selected==base || pendingDraft else{return}
        commit(.save(filename,text,picked))
    }
    func commit(_ operation:ProjectMutation,review:ReviewProposal?=nil){
        guard !busy,let binding,let parent=versions.first(where:{$0.id==base}),
              rooms==nil || rooms?.active===self else{error="项目已改变，请重新核对。";return}
        guard operation.saving || (!locked && !dirty) else{return}
        cancelBrowse()
        let editor=editorRevision,root=binding.root
        let request=ProjectCommit(binding:binding,base:parent,latest:engine==nil ? versions.first?.id:nil,operation:operation,review:review)
        if engine==nil {latestDelivery=nil}
        if let review {reviewNotice=ReviewResult(ticket:review.id,message:"正在提交 · 请等待版本回执")}
        savingText=operation.saving && review==nil;busy=true
        Task {
            defer{savingText=false;busy=false}
            var committed:Int?
            defer {
                if let review,loadedLocation==binding.location {
                    let code=review.id.uuidString.prefix(8)
                    let message=committed.map{"已提交 v\($0) · 回执 \(code)"+(base==$0 ? "":" · 请重新打开项目刷新")} ?? "未取得回执 \(code)，请重新打开项目核对，勿重复提交。"
                    reviewNotice=ReviewResult(ticket:review.id,message:message,committed:committed)
                }
            }
            do {
                let number=try await request.perform()
                committed=number
                guard loadedLocation==binding.location,self.root==root,base==parent.id else{throw Problem("项目已切换。")}
                let name=operation.focus ?? filename
                // status cannot open a project reserved by a running turn.
                // If it finishes mid-read we must also collect its receipt.
                if engine != nil {
                    let item=Version(id:number,state:"edited",files:root.appendingPathComponent("versions/\(number)/files",isDirectory:true),parent:base,changes:[:])
                    let read=ProjectBrowse(binding:binding,version:item,versions:versions,current:name,name:name,known:nil)
                    let value=try await ProjectIO.run{try read.read($0)}
                    if engine != nil {
                        versions.insert(item,at:0);base=number
                        apply(value,preserveBuffer:editor != editorRevision)
                        scheduleRemember()
                        return
                    }
                }
                let scan=ProjectRead(url:root,expected:binding.location,showAccess:!temporary && !background,selected:number,filename:name)
                let snapshot=try await ProjectIO.run{try scan.read($0)}
                guard snapshot.head==number,operation.focus==nil || snapshot.selection.document.name==name else{throw Problem("当前版本已改变。")}
                try snapshot.selection.document.checkRead()
                try install(snapshot,preserveBuffer:operation.saving && editor != editorRevision)
                // Only show an attachment actually returned by the core,
                // including the chosen new name after a collision.
                if case .add(_,let saved,_,true)=operation,!pendingAttachments.contains(saved){pendingAttachments.append(saved)}
            }catch{
                if let committed {self.error="已提交 v\(committed)，但未刷新，请重新核对。"+error.localizedDescription}
                else {self.error=error.localizedDescription}
                if engine==nil && committed==nil && request.latest==nil {try? await refreshProject(root,preservingEditor:true)}
            }
        }
    }
}
@MainActor extension Desk {
    func cancelHistory(){historyJob?.cancel();historyJob=nil}
    func earlier(){
        guard let binding,historyJob==nil,historyStart>0 else{return}
        let end=historyStart,start=max(0,end-ProjectHistory.size)
        let catalogue=versions
        let job=ProjectJob(),page=rooms?.activation,access = !temporary && !background
        historyJob=job
        Task {
            defer{if historyJob===job{historyJob=nil}}
            do {
                let lines=try await ProjectIO.run(ProjectIO.browsing,job:job){job in
                    try binding.checked(job){
                        let items=Array(catalogue.reversed().filter{$0.id>=start && $0.id<end})
                        return try ProjectHistory.read(binding.root,versions:items[...],showAccess:access,job:job)
                    }
                }
                guard historyJob===job,page==rooms?.activation,end==historyStart,loadedLocation==binding.location else{return}
                historyStart=start
                messages.insert(contentsOf:lines,at:0)
            }catch is CancellationError {}catch{if historyJob===job {self.error=error.localizedDescription}}
        }
    }
}

#if PROBE
@MainActor extension Desk {
    func waitForBrowse()async throws {
        for _ in 0..<500 {
            if browsing==nil {return}
            try await Task.sleep(for:.milliseconds(10))
        }
        throw Problem("文件读取超时")
    }
}
#endif
