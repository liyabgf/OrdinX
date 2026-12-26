import Foundation

// A worker answers one packet at a time. Framing and process cleanup are
// shared; only the saved-program caller knows about service requests.
@MainActor final class WorkerChannel {
    private let process=Process(),input=Pipe(),output=Pipe()
    var running:Bool {process.isRunning}
    func start(in contents:URL,limit:Int,receive:@escaping @MainActor (Data?)->Void)throws {
        try configureWorker(process,in:contents)
        process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)==0 else{throw CocoaError(.fileWriteUnknown)}
        try process.run()
        let reader=output.fileHandleForReading
        DispatchQueue.global(qos:.userInitiated).async {
            var line=Data()
            while true {
                let data=reader.availableData
                guard !data.isEmpty,line.count+data.count<=limit else{break}
                line.append(data)
                guard let end=line.firstIndex(of:10) else{continue}
                guard end==line.count-1 else{break}
                let packet=line;line=Data()
                DispatchQueue.main.async{receive(packet)}
            }
            DispatchQueue.main.async{receive(nil)}
        }
    }
    func send(_ bytes:Data,failed:@escaping @MainActor ()->Void){
        let writer=input.fileHandleForWriting
        DispatchQueue.global(qos:.userInitiated).async {
            do{try writer.write(contentsOf:bytes)}
            catch{DispatchQueue.main.async{failed()}}
        }
    }
    func stop(){if running {kill(process.processIdentifier,SIGKILL)}}
}
