import Foundation
import Combine

// Only the live tail observes deltas. Message history stays unchanged until a turn boundary.
@MainActor final class ReplyStream:NSObject,ObservableObject {
    @Published private(set) var text=""
    private var buffer=""
    private var flush:Task<Void,Never>?
    func append(_ delta:String){
        buffer+=delta
        guard flush==nil else{return}
        flush=Task{[weak self] in
            do{try await Task.sleep(for:.milliseconds(40))}catch{return}
            guard let self else{return}
            flush=nil
            text+=buffer
            buffer=""
        }
    }
    func replace(_ value:String){
        flush?.cancel()
        flush=nil
        buffer=""
        if text != value {text=value}
    }
}

