import Foundation
import Darwin

// Stored beside the default library. An imported library never supplies the
// location, the charter or a grant for an already bound agent.
struct AgentLocation: Codable, Equatable {
    let path: String
    let identity: String
    var url: URL {URL(fileURLWithPath:path,isDirectory:true)}

    static func exists(_ url:URL)throws ->Bool {
        var info=stat()
        if lstat(url.path,&info)==0 {return true}
        if errno==ENOENT {return false}
        throw Problem("无法检查自主空间位置，请核对磁盘与访问权限。")
    }
    // Same tuple as agent::identity. Check the lock inode as well as the
    // directory so replacing the contents in place also disconnects access.
    init(_ url:URL)throws {
        var dir=stat(), lock=stat()
        guard url.isFileURL, lstat(url.path,&dir)==0, dir.st_mode & S_IFMT == S_IFDIR,
              lstat(url.appendingPathComponent("ordinx.lock").path,&lock)==0,
              lock.st_mode & S_IFMT == S_IFREG, lock.st_nlink==1 else {
            throw Problem("找不到原自主空间或目录无效，请接回已有空间。")
        }
        path=url.resolvingSymlinksInPath().path
        identity="\(UInt32(bitPattern:dir.st_dev)):\(dir.st_ino):\(lock.st_ino)"
    }
    func check()throws {
        guard try AgentLocation(url)==self else {throw Problem("原自主空间已被替换，请核对后重新接回。")}
    }
    func inspect()throws ->Int {
        try check()
        let info=try Core.call(["desktop",path],["op":"agent","action":"inspect","identity":identity])
        guard let head=info["head"] as? Int else {throw Problem("无法确认自主空间版本。")}
        return head
    }
}

struct AgentHome: Codable {
    var revision=UUID()
    var location:AgentLocation?
    var charter=Autonomy().charter
    var grants=[String:[Autonomy.Grant]]()
    var missingLegacy=false
    // Local owner choice. Never seeded from a library, project or old session.
    var fullAccess:UUID?

    @MainActor static var directory:URL {
        let library=Desk.hostStorage
        let name=library.lastPathComponent+"-Agent"
        return library.deletingLastPathComponent().appendingPathComponent(name,isDirectory:true)
    }
    @MainActor static var record:URL {directory.appendingPathComponent("Binding.json")}
    @MainActor static var freshRoot:URL {directory.appendingPathComponent("AgentSpace",isDirectory:true)}

    static func scope(_ folder:URL)throws ->String {
        var dir=stat()
        guard lstat(folder.path,&dir)==0,dir.st_mode & S_IFMT == S_IFDIR else {
            throw Problem("资料库不可用，请核对模型账户。")
        }
        return "\(dir.st_dev):\(dir.st_ino):"+folder.resolvingSymlinksInPath().path
    }
    @MainActor static func checkDirectory()throws {
        var info=stat()
        guard lstat(directory.path,&info)==0,info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid==geteuid(),info.st_mode & 0o077==0 else {
            throw Problem("自主空间设置目录不可用，请检查访问权限。")
        }
    }
    @MainActor static func read()throws ->AgentHome {
        try checkDirectory()
        var info=stat()
        guard lstat(record.path,&info)==0,info.st_mode & S_IFMT == S_IFREG,info.st_nlink==1,
              let data=try? Data(contentsOf:record),let home=try? JSONDecoder().decode(Self.self,from:data),
              home.location != nil || home.grants.isEmpty,
              home.location.map({$0.path.hasPrefix("/") && !$0.path.utf8.contains(0) && !$0.identity.isEmpty}) ?? true else {
            throw Problem("无法读取自主空间绑定，已保留原文件。可接回已有空间，或恢复绑定后重新检查。")
        }
        return home
    }
    @MainActor func checkRevision()throws {
        guard try Self.read().revision==revision else {throw Problem("自主空间设置已变化，请重新检查。")}
    }
    @MainActor func write(initial:Bool=false)throws {
        try Self.checkDirectory()
        try JSONEncoder().encode(self).write(to:Self.record,options:initial ? .withoutOverwriting:.atomic)
    }
}

@MainActor extension Space {
    // Only the original default library can seed the host, once. Grant UUIDs
    // are also recipient history keys and must survive an in-place upgrade.
    func loadAgentHome() {
        do {
            let original=folder.standardizedFileURL.path==Desk.hostStorage.standardizedFileURL.path
            let home:AgentHome
            if try AgentLocation.exists(AgentHome.directory) {
                home=try AgentHome.read()
            }else{
                guard original,!damaged,state.agentMigrated != true else {
                    throw Problem("未找到本机自主空间绑定，请在原资料库核对。")
                }
                var imported=AgentHome()
                let old=folder.appendingPathComponent("AgentSpace",isDirectory:true)
                if let legacy=state.autonomy {imported.charter=legacy.charter}
                if try AgentLocation.exists(old) {
                    imported.location=try? AgentLocation(old)
                    imported.missingLegacy=imported.location==nil
                    if imported.location != nil,let legacy=state.autonomy {
                        imported.grants[try AgentHome.scope(folder)]=legacy.grants.filter{grant in
                            profiles.contains{$0.recipient==grant.recipient}
                        }
                    }
                }else if state.autonomy != nil {imported.missingLegacy=true}
                try FileManager.default.createDirectory(at:AgentHome.directory,withIntermediateDirectories:true,
                                                        attributes:[.posixPermissions:0o700])
                try imported.write(initial:true)
                home=imported
            }
            installHome(home)
            agentLoadError=nil
            // A later loss of the host file must not replay old permissions.
            if original,!damaged,state.autonomy != nil,!home.missingLegacy {
                try change{$0.autonomy=nil;$0.agentMigrated=true}
            }
        }catch{
            installHome(nil)
            agentLoadError=error.localizedDescription
        }
    }
    func requireHome()throws ->AgentHome {
        guard rooms==nil || rooms?.space===self else {throw Problem("资料库已切换，请重新打开自主空间。")}
        guard let home=agentHome else {throw Problem(agentLoadError ?? "自主空间绑定不可用。")}
        try home.checkRevision()
        return home
    }
    private func updateHome(_ home:AgentHome,creatingEmpty:Bool=false)throws {
        guard agentHome?.revision==home.revision else {throw Problem("请重新确认自主空间。")}
        try home.checkRevision()
        var updated=home
        updated.revision=UUID()
        try updated.write()
        installHome(updated,creatingEmpty:creatingEmpty)
    }
    var agentProblem:String? {
        if let agentLoadError {return agentLoadError}
        if agentHome?.missingLegacy==true {return "原资料库有自主空间设置，但没有找到文件目录。请接回已有空间或明确新建。"}
        do{try agentHome?.location?.check();return nil}catch{return error.localizedDescription}
    }
    func checkedLocation()throws ->AgentLocation {
        guard let location=try requireHome().location else {throw Problem(agentProblem ?? "请先接回或新建自主空间。")}
        try location.check()
        return location
    }
    // Recovery is an explicit owner choice. Do not replay any permission or
    // charter from an unreadable record. Keep its bytes for later inspection.
    func recoverAgent(_ location:AgentLocation,head:Int)throws {
        guard agentHome==nil,agentLoadError != nil,rooms?.inProgress != true,
              rooms==nil || rooms?.space===self else {throw Problem("请等待任务结束并重新检查绑定。")}
        guard try location.inspect()==head else {throw Problem("版本已变化，请重新核对。")}
        let directory=AgentHome.directory
        if try !AgentLocation.exists(directory) {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        }
        try AgentHome.checkDirectory()
        let record=AgentHome.record
        if try AgentLocation.exists(record) {
            var info=stat()
            guard lstat(record.path,&info)==0,info.st_mode & S_IFMT == S_IFREG,info.st_nlink==1 else {
                throw Problem("绑定路径异常，请检查文件类型。")
            }
            let bytes=try Data(contentsOf:record)
            guard (try? AgentHome.read())==nil else {throw Problem("已找到可用绑定，请点击重新检查。")}
            let backup=directory.appendingPathComponent("Binding-"+UUID().uuidString+".bak")
            try bytes.write(to:backup,options:.withoutOverwriting)
            guard try Data(contentsOf:record)==bytes else {throw Problem("设置已变化，请重新检查。")}
        }
        let home=AgentHome(location:location,charter:"")
        try home.write(initial:try !AgentLocation.exists(record))
        installHome(home)
        agentLoadError=nil
    }
    func connectAgent(_ location:AgentLocation,head:Int,creatingEmpty:Bool=false)throws {
        guard rooms?.inProgress != true,rooms==nil || rooms?.space===self else {throw Problem("请等待任务结束，在当前资料库操作。")}
        var home=try requireHome()
        guard try location.inspect()==head else {throw Problem("版本已变化，请重新核对。")}
        if home.location?.identity != location.identity {
            home.grants.removeAll()
            if !creatingEmpty || home.location != nil {home.fullAccess=nil}
        }
        home.location=location
        home.missingLegacy=false
        try updateHome(home,creatingEmpty:creatingEmpty)
    }
    func createAgent(confirmed:Bool=false)throws {
        let home=try requireHome()
        guard home.location==nil,confirmed || !home.missingLegacy,
              rooms?.inProgress != true else {throw Problem("请在任务结束后到自主空间核对位置。")}
        let url=AgentHome.freshRoot
        _=try Core.call(["desktop",url.path],["op":"agent","action":"create"])
        try connectAgent(AgentLocation(url),head:0,creatingEmpty:true)
    }
    func setFullAccess(_ id:UUID?)throws {
        var home=try requireHome()
        home.fullAccess=id
        try updateHome(home)
        for desk in rooms?.all ?? [] {desk.objectWillChange.send()}
    }
    func saveCharter(_ text:String)throws {
        var home=try requireHome()
        home.charter=text
        try updateHome(home)
    }
    var autonomy:Autonomy {
        let key=try? AgentHome.scope(folder)
        return Autonomy(charter:agentHome?.charter ?? "",grants:key.flatMap{agentHome?.grants[$0]} ?? [])
    }
    func changeAgentGrant(_ recipient:Recipient,enabled:Bool,direct:Bool=false)throws {
        if enabled {
            guard profiles.contains(where:{$0.recipient==recipient}) else {throw Problem("请先保存模型账户")}
            if agentHome?.location==nil {try createAgent()}
            _=try checkedLocation()
        }
        var home=try requireHome()
        let scope=try AgentHome.scope(folder)
        home.grants[scope]?.removeAll{$0.recipient==recipient && $0.forDirect==direct}
        if enabled {home.grants[scope,default:[]].append(.init(recipient:recipient,directOnly:direct))}
        try updateHome(home)
    }
}

// Snapshot for the native owner decision. No authority comes from the
// destination's legacy Personal.json, even for a byte-for-byte copy.
struct AgentLibraryReview {
    enum Choice {case keep, useIncoming, cancel}
    let current:String
    let alternative:AgentLocation?
    let alternativeHead:Int?
    let incoming:String
    let canKeep:Bool
    let accounts:String
}

@MainActor extension Space {
    func reviewAgentSwitch(to incoming:Space)throws ->AgentLibraryReview? {
        let home=try requireHome()
        guard try incoming.requireHome().revision==home.revision else {throw Problem("自主空间设置有变化，请重试。")}
        let candidate=incoming.folder.appendingPathComponent("AgentSpace",isDirectory:true)
        let exists=try AgentLocation.exists(candidate)
        let other=exists ? try? AgentLocation(candidate):nil
        let conflict=exists && (other==nil || other != home.location)
        let legacy=incoming.state.autonomy
        let currentGrants=autonomy.grants
        let targetGrants=incoming.autonomy.grants.filter{grant in incoming.profiles.contains{$0.recipient==grant.recipient}}
        guard home.fullAccess != nil || conflict || agentProblem != nil || legacy != nil || !currentGrants.isEmpty || !targetGrants.isEmpty else{return nil}
        let currentHead=try? home.location?.inspect()
        let incomingHead=conflict ? try? other?.inspect():nil
        let valid=agentProblem==nil && (home.location==nil || currentHead != nil)
        guard valid || incomingHead != nil else {throw Problem("自主空间无法核对。请先在「自主空间」接回原目录，再切换资料库。")}
        func names(_ grants:[Autonomy.Grant])->String {
            grants.isEmpty ? "无":grants.map{($0.forDirect ? "小窗 · ":"项目 · ")+$0.recipient.label}.joined(separator:"、")
        }
        let original=home.location?.path ?? "尚未绑定"
        let text=original+(currentHead.map{" · v\($0)"} ?? (valid ? "":" · 无法使用"))
        let incomingText=conflict ? candidate.path+(incomingHead.map{" · v\($0)"} ?? " · 无法使用"):""
        return AgentLibraryReview(current:text,alternative:conflict ? other:nil,alternativeHead:incomingHead,
            incoming:incomingText,canKeep:valid,accounts:(home.fullAccess == nil ? "":"继续原空间时，目标资料库中的所有模型也可操作真实 Mac。使用另一份将清除完全权限。\n")+"当前资料库已接入账户　"+names(currentGrants)+"\n继续原空间时，目标资料库已接入账户　"+names(targetGrants))
    }
}
