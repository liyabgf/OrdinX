import SwiftUI

#if FIXTURE_WORKER
// Test-only launcher for a fixed synthetic fixture, never linked into ox-panel.
// Exercises transport and rendering without claiming sandbox coverage.
func configureWorker(_ process:Process,in bundle:URL)throws {
    process.executableURL=bundle.appendingPathComponent("MacOS/ox-program")
    process.environment=["JSC_useJIT":"false"]
}
#endif
@main struct DrawingProbe {
    @MainActor static func main()async throws {
        let d=Drawing()
        func wait(_ check:()->Bool)async throws {
            for _ in 0..<550 {
                if check(){return}
                try await Task.sleep(for:.milliseconds(10))
            }
            fatalError("timeout: \(d.status)")
        }
        let script="""
        function handle(a,i,s){
          if(typeof http!='undefined'||typeof _request!='undefined'||Object.keys(i).sort().join()!='values,x,y')throw Error();
          if(a==='end') s.x=i.x;
          return [{x:s.x||10,y:2,w:+i.values.light},{x:1,y:2,text:a}];
        }
        """
        d.start(script,["light":"80"])
        if CommandLine.arguments.last=="expect-denial" {
            try await wait{d.status=="failed" || !d.marks.isEmpty}
            precondition(d.status=="failed" && d.marks.isEmpty)
            print("worker unavailable: no fallback, failed status")
            return
        }
        try await wait{d.marks.last?.text=="start"}
        precondition(d.marks.first?.w==80)
        for x in 0..<500 {d.event("drag",CGPoint(x:x,y:0))}
        d.event("end",CGPoint(x:345,y:30));d.update(["light":"71"])
        try await wait{d.marks.last?.text=="change"}
        precondition(d.marks.first?.x==345 && d.marks.first?.w==71)
        let marks=d.marks
        let image=ImageRenderer(content:Canvas{ctx,_ in for mark in marks {mark.paint(ctx)}}.frame(width:600,height:300))
        precondition(image.cgImage?.width==600)
        d.start("function handle(){return [{x:9000,y:1}]}",[:])
        try await wait{d.status=="failed"}
        precondition(d.marks.isEmpty)
        d.start("function handle(){while(true){}}",[:])
        try await wait{d.status=="failed"}
        d.start("while(true){}",[:]);d.stop()
        d.start(script,["light":"5"])
        try await wait{d.marks.last?.text=="start"}
        precondition(d.marks.first?.x==10 && d.marks.first?.w==5)
        d.stop();precondition(d.marks.isEmpty)
        // Same channel, saved-program mode: service request only gets a synthetic answer.
        let channel=WorkerChannel()
        let contents=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
        var done=false
        func send(_ object:[String:Any]){
            channel.send(try! JSONSerialization.data(withJSONObject:object)+Data([10])){fatalError("write failed")}
        }
        try channel.start(in:contents,limit:8*1024*1024){data in
            guard let data else{return}
            let packet=try! JSONSerialization.jsonObject(with:data) as! [String:Any]
            if packet["ready"] != nil {send(["action":"fixture"])}
            else if packet["request"] != nil {send(["result":23])}
            else{precondition(packet["result"] as? Int==23);done=true}
        }
        send(["program":"function handle(){return http({service:'fixture'})}"])
        try await wait{done};channel.stop()
        print("saved program channel with synthetic service reply passed")
        print("synthetic worker → gesture, change, raster, invalid geometry, timeout, immediate reuse passed")
    }
}
