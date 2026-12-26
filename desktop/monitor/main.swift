import Cocoa

// No project, storage or model code is linked into this client.
final class Monitor:NSObject,NSApplicationDelegate {
    let label=NSTextField(labelWithString:"正在连接…")
    var window:NSWindow!
    func applicationDidFinishLaunching(_ note:Notification){
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:340,height:96),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.title="OrdinX · 运行状态"
        window.isReleasedWhenClosed=false
        window.isRestorable=false
        window.level = .floating
        label.alignment = .center
        label.font = .systemFont(ofSize:17,weight:.medium)
        label.frame=NSRect(x:8,y:32,width:324,height:30)
        window.contentView?.addSubview(label)
        window.center();window.makeKeyAndOrderFront(nil)
        DispatchQueue.global().async { [weak self] in
            while let line=readLine(){
                let parts=line.split(separator:" ")
                guard parts.count==2,let count=Int(parts[1]),
                      let mode=["normal":"运行中","direct":"仅小窗可用","paused":"已暂停","safe":"安全启动"][String(parts[0])] else{break}
                #if PROBE
                if CommandLine.arguments.last=="hang" {
                    DispatchQueue.main.async{
                        FileHandle.standardOutput.write(Data("blocked\n".utf8))
                        Thread.sleep(forTimeInterval:15)
                    }
                }
                if CommandLine.arguments.last=="exit",count>0 {_exit(79)}
                #endif
                DispatchQueue.main.async{self?.label.stringValue="\(mode)　·　\(count) 项任务"}
            }
            // The channel owns this stateless window, even if its UI thread is stuck.
            _exit(0)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{true}
}
let app=NSApplication.shared,monitor=Monitor()
app.setActivationPolicy(.accessory)
app.delegate=monitor
app.run()
