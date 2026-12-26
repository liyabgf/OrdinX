import SwiftUI

// Only this value crosses back from the worker. No requests or event forwarding.
struct Mark:Decodable {
    let x,y:Double
    var w,h:Double?
    var text:String?
    var rgb:UInt32?
    var valid:Bool {
        abs(x)<=2048 && abs(y)<=2048 && (0...2048).contains(w ?? 0) && (0...2048).contains(h ?? 0) && (text?.utf8.count ?? 0)<=256
    }
    func paint(_ context:GraphicsContext){
        let n=rgb ?? 0x2983CC
        let color=GraphicsContext.Shading.color(Color(red:Double(n>>16 & 255)/255,green:Double(n>>8 & 255)/255,blue:Double(n & 255)/255))
        let box=CGRect(x:x,y:y,width:w ?? 12,height:h ?? w ?? 12)
        if let text {
            var label=context.resolve(Text(verbatim:text).font(.system(size:18)))
            label.shading=color;context.draw(label,at:box.origin,anchor:.topLeading)
        }else{context.fill(h==nil ? Path(ellipseIn:box):Path(box),with:color)}
    }
}

@MainActor final class Drawing:ObservableObject {
    @Published private(set) var marks=[Mark]()
    @Published private(set) var status="disabled"
    private var process:WorkerChannel?
    private var pending=[[String:Any]]()
    private var state=[String:Any]()
    private var waiting=false
    private var values=[String:String]()
    private var timer:Task<Void,Never>?
    func stop(_ reason:String="disabled"){
        timer?.cancel();timer=nil
        process?.stop()
        process=nil;pending=[];waiting=false;state=[:];values=[:];marks=[];status=reason
    }
    func start(_ source:String,_ fields:[String:String]){
        stop()
        let p=WorkerChannel()
        let contents=URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
        do{
            try p.start(in:contents,limit:65536){[weak self,weak p] packet in
                guard let self,let p,self.process===p else{return}
                if let packet {self.receive(packet,p)}else{self.stop("failed")}
            }
        }catch{stop("failed");return}
        process=p;status="starting";values=fields
        write(["program":source,"drawing":true],p)
    }
    func update(_ fields:[String:String]){
        guard process != nil,values != fields else{return}
        values=fields;event("change")
    }
    func event(_ action:String,_ point:CGPoint = .zero){
        guard status=="running" || status=="initializing" else{return}
        let packet:[String:Any]=["action":action,"input":["values":values,"x":point.x,"y":point.y] as [String:Any]]
        if (action=="drag" || action=="change"),pending.last?["action"] as? String==action {pending.removeLast()}
        guard pending.count<64 else{stop("failed");return}
        pending.append(packet);flush()
    }
    private func flush(){
        guard let process,!waiting,!pending.isEmpty else{return}
        var packet=pending.removeFirst();packet["state"]=state;write(packet,process)
    }
    private func write(_ packet:[String:Any],_ p:WorkerChannel){
        guard let data=try? JSONSerialization.data(withJSONObject:packet),data.count<=98304 else{stop("failed");return}
        waiting=true
        timer=Task{[weak self] in
            try? await Task.sleep(for:.seconds(4))
            if !Task.isCancelled,self?.process===p {self?.stop("failed")}
        }
        p.send(data+Data([10])){[weak self] in if self?.process===p {self?.stop("failed")}}
    }
    private func receive(_ data:Data,_ p:WorkerChannel){
        guard process===p else{return}
        timer?.cancel();timer=nil;waiting=false
        guard let packet=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else{stop("failed");return}
        if status=="starting" {
            guard packet["ready"] as? Bool==true else{stop("failed");return}
            status="initializing";event("start");return
        }
        struct Reply:Decodable {let result:[Mark]}
        guard let next=packet["state"] as? [String:Any],let reply=try? JSONDecoder().decode(Reply.self,from:data),
              reply.result.count<=512,reply.result.allSatisfy(\.valid) else{stop("failed");return}
        state=next;marks=reply.result
        if status=="initializing" {status="running"}
        flush()
    }
}

struct DrawingView:View {
    @ObservedObject var drawing:Drawing
    let frame:PanelFrame
    let enable:(PanelFrame)->Void
    private typealias Flag = SwiftUI.State<Bool>
    @Flag private var review=false
    var body:some View {
        VStack(alignment:.leading){
            HStack {
                Text("自制画布 · 临时状态").font(.caption.bold())
                Spacer()
                if drawing.status=="disabled" || drawing.status=="failed" {
                    if drawing.status=="failed" {Text("运行失败").foregroundStyle(.orange)}
                    Button("检查并启用…"){review=true}
                }else{Button("停用"){drawing.stop()}}
            }
            if drawing.status=="running" {
                GeometryReader{geo in
                    Canvas{ctx,size in
                        ctx.scaleBy(x:size.width/600,y:size.height/300)
                        for mark in drawing.marks {mark.paint(ctx)}
                    }.background(.white).clipped().contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged{event in
                        drawing.event("drag",point(event,geo.size))
                    }.onEnded{event in drawing.event("end",point(event,geo.size))})
                }.aspectRatio(2,contentMode:.fit)
            }
        }.sheet(isPresented:$review){
            VStack(alignment:.leading){
                Text("仅运行本版离线脚本，读取本面板控件值和画布手势。不读取对话。改脚本或字段、停用或关闭会清空画布。不要用于存放唯一成果。")
                ScrollView{Text(verbatim:frame.spec.drawing ?? "").font(.body.monospaced()).textSelection(.enabled)}
                HStack{Button("取消"){review=false};Spacer();Button("启用这一版"){review=false;enable(frame)}}
            }.padding().frame(width:480,height:360)
        }
    }
    private func point(_ e:DragGesture.Value,_ size:CGSize)->CGPoint {
        CGPoint(x:e.location.x*600/max(1,size.width),y:e.location.y*300/max(1,size.height))
    }
}
