import Foundation
import Darwin

struct MacStopFailure:LocalizedError {
    let pid:pid_t
    let code:Int32
    var errorDescription:String? {"未能停止 Mac 命令（PID \(pid)，系统错误 \(code)）。它可能仍在运行，请在活动监视器中核对。"}
}

// Unlike verify_local, this runs on the actual Mac. Launch synchronously on
// the actor that checked the grant; drain in bounded slices, never wait on EOF
// from an app that inherited stdout. Only signal a dedicated process group.
@MainActor enum MacCommand {
    static func run(_ args:Object)async throws->Object {
        guard let command=args["command"] as? String,!command.isEmpty,command.utf8.count<=65536,
              !command.utf8.contains(0) else{throw Problem("请提供有效命令（不超过 64 KiB）")}
        let home=NSHomeDirectory()
        let cwd=args["cwd"] as? String ?? home
        guard cwd.hasPrefix("/"),!cwd.utf8.contains(0) else{throw Problem("请使用绝对目录路径")}
        let task=Process(),pipe=Pipe()
        let reader=pipe.fileHandleForReading,fd=reader.fileDescriptor
        defer{try? reader.close();try? pipe.fileHandleForWriting.close()}
        guard fcntl(fd,F_SETFL,O_NONBLOCK)==0 else{throw Problem("无法建立命令输出通道")}
        task.executableURL=URL(fileURLWithPath:"/bin/bash")
        task.arguments=["--noprofile","--norc","-c",command]
        task.currentDirectoryURL=URL(fileURLWithPath:cwd,isDirectory:true)
        task.environment=["HOME":home,"PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                          "USER":NSUserName(),"TMPDIR":NSTemporaryDirectory(),"LANG":"en_US.UTF-8"]
        task.standardInput=FileHandle.nullDevice;task.standardOutput=pipe;task.standardError=pipe
        try Task.checkCancellation()
        try task.run()
        let pid=task.processIdentifier
        let group=pid>1 && getpgid(pid)==pid && pid != getpgrp()
        let deadline=ContinuousClock.now.advanced(by:.seconds(300))
        var data=Data(),buffer=[UInt8](repeating:0,count:16384)
        let limit=65536
        var cut=false
        do {
            while true {
                try Task.checkCancellation()
                guard ContinuousClock.now<deadline else{throw Problem("命令超时，请核对已产生的更改。")}
                let running=task.isRunning
                var drained=false
                for _ in 0..<16 {
                    let n=Darwin.read(fd,&buffer,buffer.count)
                    if n<0 && errno==EINTR {continue}
                    guard n>=0 || errno==EAGAIN else{throw Problem("无法读取命令输出")}
                    if n<=0 {drained=true;break}
                    let take=min(n,limit-data.count)
                    data.append(contentsOf:buffer.prefix(take));cut = cut || take<n
                }
                if !running && drained {break}
                try await Task.sleep(for:.milliseconds(drained ? 25:1))
            }
        } catch {
            if task.isRunning {
                let target=group && getpgid(pid)==pid ? -pid:pid
                if kill(target,SIGKILL) != 0 {
                    let reason=errno
                    if reason != ESRCH {throw MacStopFailure(pid:pid,code:reason)}
                }
            }
            throw error
        }
        return ["operation":"run","cwd":cwd,"exit":Int(task.terminationStatus),
                "output":String(decoding:data,as:UTF8.self),"truncated":cut]
    }
}
