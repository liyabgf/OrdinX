import CoreGraphics
import Foundation

// All events are constructed locally. Only the host supplies a live event sink.
@MainActor enum DesktopInput {
    struct Frame {
        let display:CGDirectDisplayID
        let bounds:CGRect
        let width:Int,height:Int
        func point(x:Int,y:Int,display:CGDirectDisplayID,bounds:CGRect)->CGPoint? {
            guard display==self.display,bounds==self.bounds,bounds.width>0,bounds.height>0,
                  x>=0,y>=0,x<width,y<height else{return nil}
            return CGPoint(x:bounds.minX+CGFloat(x)*bounds.width/CGFloat(width),
                           y:bounds.minY+CGFloat(y)*bounds.height/CGFloat(height))
        }
    }
    static func mouse(_ type:CGEventType,_ point:CGPoint,button:CGMouseButton = .left,count:Int = 1)throws->CGEvent {
        guard let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:button) else{throw InputError()}
        event.setIntegerValueField(.mouseEventClickState,value:Int64(count))
        return event
    }
    struct InputError:LocalizedError {var errorDescription:String?{"无法创建输入事件"}}

    static func drag(from:CGPoint,to:CGPoint,check:@MainActor ()throws->Void,send:(CGEvent)->Void)async throws {
        let down=try mouse(.leftMouseDown,from)
        let up=try mouse(.leftMouseUp,from)
        try check()
        send(down)
        // On cancellation release at the last posted point, not the destination.
        defer{send(up)}
        for i in 1...20 {
            try await Task.sleep(nanoseconds:12_000_000)
            try check()
            let t=CGFloat(i)/20
            let p=CGPoint(x:from.x+(to.x-from.x)*t,y:from.y+(to.y-from.y)*t)
            let step=try mouse(.leftMouseDragged,p)
            up.location=p
            send(step)
        }
    }

    static func chunks(_ text:String)->[[UInt16]] {
        var result=[[UInt16]](),part=[UInt16]()
        for scalar in text.unicodeScalars {
            let units=String(scalar).utf16
            if part.count+units.count>20 {result.append(part);part=[]}
            part.append(contentsOf:units)
        }
        if !part.isEmpty {result.append(part)}
        return result
    }
    static func type(_ text:String,check:@MainActor ()async throws->Void,send:(CGEvent)->Void)async throws {
        for (index,units) in chunks(text).enumerated() {
            if index>0 {try await Task.sleep(nanoseconds:8_000_000)}
            try await check()
            try Task.checkCancellation()
            guard let down=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:true),
                  let up=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:false) else{throw InputError()}
            units.withUnsafeBufferPointer {down.keyboardSetUnicodeString(stringLength:$0.count,unicodeString:$0.baseAddress!)}
            send(down);send(up)
        }
    }
}
