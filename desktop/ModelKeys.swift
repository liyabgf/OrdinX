import CryptoKit
import Darwin
import Foundation

// Model credentials are device-local. Keep them outside projects, library
// exports and user-selected restore locations, even for alternate spaces.
struct ModelKeys {
    let library:URL
    static var directory:URL {
        #if PROBE
        guard let storage=ProcessInfo.processInfo.environment["ORDINX_TEST_STORAGE"] else {
            preconditionFailure("Missing isolated probe storage")
        }
        let base=URL(fileURLWithPath:storage).deletingLastPathComponent()
        #else
        let base=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        #endif
        return base.appendingPathComponent("OrdinX-Public-ModelKeys",isDirectory:true)
    }
    private func context(_ profile:ModelProfile)throws->Data {
        try JSONEncoder().encode([library.standardizedFileURL.path,profile.id.uuidString,
                                  profile.recipient.address,profile.recipient.name])
    }
    private func inDirectory<T>(create:Bool=false,_ work:(Int32)throws->T)throws->T {
        let path=Self.directory.path
        if create && mkdir(path,0o700) != 0 && errno != EEXIST {throw Problem("无法创建本机密钥目录")}
        let fd=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw Problem("未找到本机密钥，请在模型设置中重新填写")}
        defer{close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==geteuid(),info.st_mode & 0o077==0 else{
            throw Problem("本机密钥目录权限异常")
        }
        return try work(fd)
    }
    private func readFile(_ file:String,at dir:Int32)throws->Data? {
        let fd=openat(dir,file,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC)
        if fd<0 && errno==ENOENT{return nil}
        guard fd>=0 else{throw Problem("无法打开本机密钥文件")}
        defer{close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0, info.st_uid==geteuid(), info.st_mode & 0o077==0,
              info.st_mode & S_IFMT==S_IFREG,info.st_nlink==1 else{throw Problem("本机密钥文件权限异常")}
        return try FileHandle(fileDescriptor:fd,closeOnDealloc:false).readToEnd() ?? Data()
    }
    private func createFile(_ file:String,_ bytes:Data,at dir:Int32)throws {
        let tmp="."+UUID().uuidString
        let fd=openat(dir,tmp,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else{throw Problem("无法保存本机密钥")}
        defer{close(fd);unlinkat(dir,tmp,0)}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:false)
        try handle.write(contentsOf:bytes)
        try handle.synchronize()
        guard linkat(dir,tmp,dir,file,0)==0 else{throw Problem("无法保存密钥，已有文件不会被覆盖")}
    }
    private func master(at dir:Int32,create:Bool=false)throws->SymmetricKey {
        if let data=try readFile("local.key",at:dir) {
            guard data.count==32 else{throw Problem("本机加密密钥损坏")}
            return SymmetricKey(data:data)
        }
        guard create else{throw Problem("本机加密密钥缺失")}
        let key=SymmetricKey(size:.bits256)
        try createFile("local.key",key.withUnsafeBytes{Data($0)},at:dir)
        return key
    }
    func save(_ token:String,for profile:ModelProfile)throws {
        try inDirectory(create:true){dir in
            let box=try AES.GCM.seal(Data(token.utf8),using:master(at:dir,create:true),authenticating:context(profile))
            guard let bytes=box.combined else{throw Problem("无法加密模型密钥")}
            try createFile(profile.id.uuidString,bytes,at:dir)
        }
    }
    func read(_ profile:ModelProfile)throws->String {
        try inDirectory{dir in
            guard let data=try readFile(profile.id.uuidString,at:dir),
                  let token=try? AES.GCM.open(AES.GCM.SealedBox(combined:data),using:master(at:dir),authenticating:context(profile)),
                  let string=String(data:token,encoding:.utf8),!string.isEmpty else{
                throw Problem("本机密钥缺失或与当前账户不匹配，请重新填写")
            }
            return string
        }
    }
    func remove(_ profile:ModelProfile)throws {
        guard FileManager.default.fileExists(atPath:Self.directory.path) else{return}
        try inDirectory{dir in
            guard try readFile(profile.id.uuidString,at:dir) != nil else{return}
            _=try read(profile)
            guard unlinkat(dir,profile.id.uuidString,0)==0 || errno==ENOENT else{throw Problem("无法移除本机密钥")}
        }
    }
}
