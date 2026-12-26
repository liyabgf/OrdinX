import Foundation
import Darwin

// No blocking pipe operations or waits on the client. One frame
// in flight, one bounded request buffer; no growing queues for a frozen client.
@MainActor final class ProjectLink {
    private var process:Process?
    private var reader:FileHandle?,writer:FileHandle?
    private var response:Task<Void,Never>?
    private var pump:Task<Void,Never>?
    private var input=Data(),output=Data()
    private var channel:ProjectChannel?
    private(set) var surface:ProjectSurface = .project
    var connected:Bool {process != nil}
    private var focusRequested=false
    func focus(){focusRequested=true}
    var closed:((String?)->Void)?
    #if PROBE
    var scenario=""
    var child:Process?{process}
    var lastFrame:ProjectFrame?
    var blockReport:Pipe?
    #endif
    func connect(_ runtime:AgentRuntime,surface:ProjectSurface = .project)throws {
        let next=try ProjectChannel(runtime)
        let child=Process(),requests=Pipe(),frames=Pipe()
        child.executableURL=Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ox-project")
        child.environment=["PATH":"/usr/bin:/bin"]
        child.standardInput=frames;child.standardOutput=requests;child.standardError=FileHandle.nullDevice
        child.arguments=[surface.rawValue]
        #if PROBE
        child.arguments?.append(scenario);lastFrame=nil
        if scenario=="startup-hang" || scenario=="hang" {
            blockReport=Pipe();child.standardError=blockReport!
        }
        #endif
        let rx=requests.fileHandleForReading,tx=frames.fileHandleForWriting
        guard fcntl(tx.fileDescriptor,F_SETNOSIGPIPE,1)==0,
              fcntl(tx.fileDescriptor,F_SETFL,O_NONBLOCK)==0,
              fcntl(rx.fileDescriptor,F_SETFL,O_NONBLOCK)==0 else{throw Problem("无法建立对话通道。")}
        try child.run()
        disconnect()
        self.surface=surface;reader=rx;writer=tx;process=child;channel=next
        pump=Task{[weak self] in
            var deadline=ContinuousClock.now.advanced(by:.seconds(12))
            while !Task.isCancelled {
                guard let self,self.process===child else{return}
                if !child.isRunning {
                    let failed=child.terminationStatus != 0 || child.terminationReason != .exit
                    self.disconnect()
                    self.closed?(failed ? "\(surface.title)异常退出。请查看任务，核对后再发送。":nil)
                    return
                }
                do {
                    if try self.step() {deadline=ContinuousClock.now.advanced(by:.seconds(12))}
                    if ContinuousClock.now>deadline {throw Problem("超时")}
                }catch{
                    self.disconnect()
                    self.closed?("\(self.surface.title)已断开。请核对当前项目和任务，再重新接入。")
                    return
                }
                do{try await Task.sleep(for:.milliseconds(20))}catch{return}
            }
        }
    }
    func disconnect(){
        focusRequested=false
        pump?.cancel();pump=nil
        response?.cancel();response=nil
        try? reader?.close();try? writer?.close()
        reader=nil;writer=nil;process=nil;channel=nil
        input=Data();output=Data()
    }
    private func step()throws->Bool {
        let invalid=Problem("通道已关闭")
        guard let reader,let writer,let channel else{throw invalid}
        if response != nil {return true} // Host I/O is not a stalled client.
        if output.isEmpty {
            var bytes=[UInt8](repeating:0,count:65536)
            let n=Darwin.read(reader.fileDescriptor,&bytes,bytes.count)
            if n<0 && (errno==EAGAIN || errno==EINTR){return false}
            if n==0 {return false} // Process termination checked by the pump.
            guard n>0,input.count+n<=ProjectFrame.maxRequest else{throw invalid}
            input.append(contentsOf:bytes.prefix(n))
            guard let end=bytes.prefix(n).firstIndex(of:10) else{return true}
            guard end==n-1 else{throw invalid}
            let request=try JSONDecoder().decode(ProjectPoll.self,from:input)
            input=Data()
            // Keep polling process liveness during host I/O. Only the same
            // connection can receive this frame or be closed by its error.
            response=Task{[weak self] in
                do {
                    var frame=try await channel.respond(request)
                    guard let self,self.channel===channel,!Task.isCancelled else{return}
                    if self.focusRequested {frame.focus=true;self.focusRequested=false}
                    #if PROBE
                    self.lastFrame=frame
                    #endif
                    var bytes=try JSONEncoder().encode(frame)
                    bytes.append(10)
                    guard bytes.count<=ProjectFrame.maxReply else{throw invalid}
                    self.output=bytes
                    self.response=nil
                }catch{
                    guard let self,self.channel===channel else{return}
                    self.disconnect()
                    self.closed?("\(self.surface.title)已断开。请核对当前项目和任务，再重新接入。")
                }
            }
            return true
        }
        let n=output.withUnsafeBytes{Darwin.write(writer.fileDescriptor,$0.baseAddress,$0.count)}
        if n<0 && (errno==EAGAIN || errno==EINTR){return false}
        guard n>0 else{throw invalid}
        output.removeFirst(n)
        return true
    }
}
