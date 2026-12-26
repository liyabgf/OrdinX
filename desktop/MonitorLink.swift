import Foundation
import Combine
import Darwin

// Built-in read-only surface. One-way, bounded, lossy snapshots: never wait for
// a renderer or let its exit deliver SIGPIPE to the owner host.
@MainActor final class MonitorLink:ObservableObject {
    @Published private(set) var connected=false
    private var process:Process?
    private var writer:FileHandle?
    private var timer:Task<Void,Never>?
    #if PROBE
    var faultForProbe=""
    var reportForProbe:Pipe?
    var childForProbe:Process?{process}
    #endif
    func connect(_ runtime:AgentRuntime)throws{
        guard process==nil else{return}
        let child=Process(),pipe=Pipe()
        child.executableURL=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ox-monitor")
        child.environment=["PATH":"/usr/bin:/bin"]
        child.standardInput=pipe
        child.standardOutput=FileHandle.nullDevice
        child.standardError=FileHandle.nullDevice
        #if PROBE
        if !faultForProbe.isEmpty {
            child.arguments=[faultForProbe]
            reportForProbe=Pipe()
            child.standardOutput=reportForProbe!
        }
        #endif
        let handle=pipe.fileHandleForWriting,fd=handle.fileDescriptor
        guard fcntl(fd,F_SETNOSIGPIPE,1)==0,fcntl(fd,F_SETFL,O_NONBLOCK)==0 else{throw Problem("无法建立状态通道。")}
        child.terminationHandler={ [weak self] ended in
            Task{@MainActor in if self?.process===ended {self?.disconnect()}}
        }
        try child.run()
        process=child;writer=handle;connected=true
        timer=Task{[weak self,weak runtime] in
            while !Task.isCancelled {
                guard let status=runtime?.publicStatus else{self?.disconnect();return}
                self?.send(status+"\n")
                do{try await Task.sleep(for:.milliseconds(500))}catch{return}
            }
        }
    }
    private func send(_ frame:String){
        guard let writer else{return}
        let n=frame.withCString{Darwin.write(writer.fileDescriptor,$0,frame.utf8.count)}
        if n<0 && (errno==EAGAIN || errno==EINTR){return}
        if n != frame.utf8.count {disconnect()}
    }
    func disconnect(){
        timer?.cancel();timer=nil
        try? writer?.close();writer=nil
        process=nil;connected=false
    }
}
