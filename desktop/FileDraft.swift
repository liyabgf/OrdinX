import Foundation
import CryptoKit
import Darwin

// Local owner scratch, never a version or input to the model. One slot per
// library + project identity + filename. All writers use the same CAS lock.
struct FileDrafts:Sendable {
    let home:URL
    let library:String
    let project:AgentLocation
    private static let lock=NSLock()
    private func digest(_ text:String)->String {
        SHA256.hash(data:Data(text.utf8)).map{String(format:"%02x",$0)}.joined()
    }
    private var folder:URL {
        home.appendingPathComponent("FileDrafts-"+digest(library+"\0"+project.path+"\0"+project.identity),isDirectory:true)
    }
    struct Record:Codable,Sendable {
        let name:String
        let base:Int
        let original:String
        let revision:UUID
        let body:DraftBody
    }
    private func exists()throws->Bool {
        if try AgentLocation.exists(home){_=try AgentHome.scope(home)}
        guard try AgentLocation.exists(folder) else{return false}
        var st=stat()
        guard lstat(folder.path,&st)==0,st.st_mode & S_IFMT == S_IFDIR,st.st_uid==geteuid(),st.st_mode & 0o077==0 else{throw Problem("草稿目录不可用")}
        return true
    }
    private func url(_ name:String)->URL {folder.appendingPathComponent(digest(name)+".plist")}
    private func decode(_ file:URL)throws->Record {
        var st=stat()
        guard lstat(file.path,&st)==0,st.st_mode & S_IFMT == S_IFREG,st.st_nlink==1,st.st_size<2_000_000 else{throw Problem("草稿文件无效")}
        let r=try PropertyListDecoder().decode(Record.self,from:Data(contentsOf:file))
        guard url(r.name)==file,r.name.utf8.count<=640,r.base>=0,r.body.valid,r.original.utf8.count<=DraftBody.limit else{throw Problem("草稿损坏")}
        return r
    }
    private func get(_ name:String)throws->Record? {
        guard try exists(),try AgentLocation.exists(url(name)) else{return nil}
        let r=try decode(url(name))
        guard r.name.utf8.elementsEqual(name.utf8) else{throw Problem("草稿不匹配")}
        return r
    }
    func read(_ name:String)throws->Record? {
        Self.lock.lock();defer{Self.lock.unlock()}
        return try get(name)
    }
    func names()throws->[String] {
        guard try exists() else{return []}
        let files=try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey]).filter{$0.pathExtension=="plist"}
        guard files.count<=20000 else{throw Problem("草稿目录过大")}
        let dated=try files.map{file in
            (file.lastPathComponent,try file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate ?? Date.distantPast)
        }
        return dated.sorted{$0.1==$1.1 ? $0.0<$1.0:$0.1>$1.1}.map{$0.0}
    }
    func entry(_ key:String)throws->Record {try decode(folder.appendingPathComponent(key))}
    func change(_ session:DraftSession,_ body:DraftBody?)throws->UUID? {
        Self.lock.lock();defer{Self.lock.unlock()}
        guard try get(session.name)?.revision==session.revision else{throw Problem("草稿已由其他入口更新")}
        let file=url(session.name)
        guard let body else{
            if session.revision != nil {try FileManager.default.removeItem(at:file)}
            return nil
        }
        guard body.valid else{throw Problem("无效草稿")}
        if try !exists(){
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            guard try exists() else{throw Problem("草稿目录不可用")}
        }
        let r=Record(name:session.name,base:session.base,original:session.original,revision:UUID(),body:body)
        try PropertyListEncoder().encode(r).write(to:file,options:.atomic)
        return r.revision
    }
}
struct DraftSession:Sendable {
    let store:FileDrafts
    let name:String
    let base:Int
    let original:String
    var revision:UUID?
    let ticket=UUID()
    func checkpoint()async throws->FileDrafts.Record? {
        try await ProjectIO.run(ProjectIO.browsing){_ in try store.read(name)}
    }
}
