import Foundation
import Darwin

// One writer of the *live name*: the main actor. Encoding and bulk I/O
// produce private, disposable files. No worker can publish a late save.
final class StagedIndex:Sendable {
    private let directory:Int32
    private let name=".library-"+UUID().uuidString+".tmp"
    private let storage:URL
    private let scope:String
    init(_ library:Library,at storage:URL,scope:String,job:ProjectJob)throws {
        self.storage=storage;self.scope=scope
        let bytes=try JSONEncoder().encode(library)
        try job.check()
        guard try AgentHome.scope(storage)==scope else{throw Problem("资料库已切换。")}
        let fd=open(storage.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)}
        // The descriptor pins both cleanup and rename to this directory.
        let file=openat(fd,name,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC,0o600)
        guard file>=0 else{
            let code=errno;close(fd);throw POSIXError(POSIXErrorCode(rawValue:code) ?? .EIO)
        }
        directory=fd
        let handle=FileHandle(fileDescriptor:file,closeOnDealloc:true)
        try handle.write(contentsOf:bytes)
        try handle.close()
    }
    deinit {
        let fd=directory,path=name
        ProjectIO.writes.addOperation {unlinkat(fd,path,0);close(fd)}
    }
    @MainActor func commit()throws {
        var opened=stat(),current=stat()
        guard try AgentHome.scope(storage)==scope,fstat(directory,&opened)==0,lstat(storage.path,&current)==0,
              opened.st_dev==current.st_dev,opened.st_ino==current.st_ino else{throw Problem("资料库已切换。")}
        guard renameat(directory,name,directory,"library.json")==0 else{
            throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
        }
    }
}

extension Library {
    func stage(at storage:URL,scope:String,job:ProjectJob=ProjectJob())async throws->StagedIndex {
        return try await ProjectIO.run(ProjectIO.writes,job:job){job in
            dispatchPrecondition(condition:.notOnQueue(.main))
            return try StagedIndex(self,at:storage,scope:scope,job:job)
        }
    }
}

@MainActor extension Desk {
    // Fold both sides of a switch into one library image. Persisting the
    // departing project does not require its volume to remain mounted.
    func index(over prior:Library?=nil,model:Provider?=nil,windowText:String?=nil)throws->Library {
        guard !unreadableLibrary else{throw Problem("对话索引无法读取，未覆盖原文件。")}
        let model=model ?? provider
        let input=windowText ?? goal
        let fromWindow=windowText==nil ? inputFromWindow:!input.isEmpty
        var places=prior?.places ?? recent
        let blank=root==nil && !temporary
        let scratch=blank ? input:(prior?.unsent ?? unsent)
        let shared=blank ? fromWindow:(prior.map{$0.unsentFromWindow==true} ?? unsentFromWindow)
        if let root,!temporary {
            guard let loadedLocation else{throw Problem("无法核对项目身份。")}
            var saved:[Int]?
            if case .selection(let range)=selection?.indices,!dirty{
                let r=NSRange(range,in:text)
                saved=[r.location,r.length]
            }
            let state=Place(path:root.path,title:heading,file:filename,base:base,version:selected,pane:pane.rawValue,input:input,range:saved,citation:citation,currentOnly:currentOnly,location:loadedLocation,inputFromWindow:fromWindow ? true:nil,pending:pendingProject)
            places.removeAll{$0.path==root.path}
            places.insert(state,at:0)
        }
        return Library(places:places,address:model.address,model:model.modelID,streaming:model.streaming,unsent:scratch,selectedAccount:model.account,unsentFromWindow:shared ? true:nil)
    }
    func accept(_ library:Library){
        recent=library.places;unsent=library.unsent ?? "";unsentFromWindow=library.unsentFromWindow==true
    }
    private var ownsIndex:Bool {
        !temporary && (rooms==nil || (rooms?.active===self && rooms?.projectsLoaded==true))
    }
    // The submitted text is owned by pendingProject now, not both fields.
    func rememberSubmission()throws {
        guard ownsIndex,root != nil,pendingProject != nil else{throw Problem("项目输入暂时无法保存。")}
        persistence?.cancel()
        let library=try index(windowText:"")
        try StagedIndex(library,at:storage,scope:space.projectScope(),job:ProjectJob()).commit()
        accept(library)
    }
    // Synchronous barrier for quit, account settings and legacy callers.
    func remember()throws {
        persistence?.cancel()
        guard ownsIndex else{return}
        let library=try index()
        let scope=try space.projectScope()
        try StagedIndex(library,at:storage,scope:scope,job:ProjectJob()).commit()
        accept(library)
    }
    func checkpoint(windowText:String?=nil,validate:()throws->Void={})async throws {
        guard ownsIndex else{throw CancellationError()}
        let page=rooms?.activation,composer=composerRevision,folder=storage
        let library=try index(windowText:windowText)
        let stage=try await library.stage(at:folder,scope:space.projectScope())
        try Task.checkCancellation()
        guard ownsIndex,page==rooms?.activation,folder==storage,composer==composerRevision,
              try index(windowText:windowText)==library else{throw CancellationError()}
        try validate()
        try stage.commit()
        accept(library)
        if let windowText {
            persistence?.cancel()
            restoreInput(windowText,fromWindow:true)
        }
    }
    func scheduleRemember(){
        persistence?.cancel()
        guard ownsIndex else{return}
        persistence=Task{[weak self] in
            do {
                try await Task.sleep(for:.milliseconds(350))
                try await self?.checkpoint()
            }catch is CancellationError {}catch{
                if !Task.isCancelled,self?.ownsIndex==true {self?.error=error.localizedDescription}
            }
        }
    }
}
