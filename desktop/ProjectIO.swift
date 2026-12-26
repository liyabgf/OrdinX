import Foundation
import os

// Blocking file operations and waits for read-only core commands belong on
// bounded worker queues, not MainActor or Swift's cooperative thread pool.
// An unresponsive project volume must not monopolise the index writer.
enum ProjectIO {
    private static func queue(_ name:String,_ width:Int)->OperationQueue {
        let queue=OperationQueue()
        queue.name="OrdinX.projects."+name
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount=width
        return queue
    }
    static let reads=queue("read",2)
    static let browsing=queue("browse",2)
    static let identity=queue("identity",1)
    static let rendering=queue("render",1)
    static let commits=queue("commit",2)
    static let writes=queue("index",1)
    // Do not use the cancelable read bridge for side effects. A caller must
    // learn whether a submitted write succeeded even if the view is closed.
    static func commit<T:Sendable>(_ work:@escaping @Sendable ()throws->T)async throws->T {
        try await withCheckedThrowingContinuation { continuation in
            commits.addOperation {continuation.resume(with:Result(catching:work))}
        }
    }
    static func run<T:Sendable>(_ queue:OperationQueue=reads,job:ProjectJob=ProjectJob(),
                                _ work:@escaping @Sendable (ProjectJob)throws->T)async throws->T {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try job.check()
            let result:T=try await withCheckedThrowingContinuation { continuation in
                // The waiter can leave even when a filesystem call cannot be
                // interrupted. Exactly one of cancel and finish resumes it.
                guard job.begin({continuation.resume(throwing:CancellationError())}) else{return}
                queue.addOperation {
                    let value=Result {
                        try job.check()
                        let result=try work(job)
                        try job.check()
                        return result
                    }
                    if job.finish(){continuation.resume(with:value)}
                }
            }
            try Task.checkCancellation()
            try job.check()
            return result
        } onCancel:{job.cancel()}
    }
}

// One owner, sequential reads. Only status/peers register a process here;
// cancelling navigation cannot terminate an agent turn or a committed edit.
final class ProjectJob:Sendable {
    private struct State:Sendable {
        var cancelled=false
        var child:Process?
        var wake:(@Sendable ()->Void)?
    }
    private let state=OSAllocatedUnfairLock(initialState:State())
    fileprivate func begin(_ wake:@escaping @Sendable ()->Void)->Bool {
        let started=state.withLock { value in
            guard !value.cancelled else{return false}
            precondition(value.wake==nil)
            value.wake=wake
            return true
        }
        if !started {wake()}
        return started
    }
    fileprivate func finish()->Bool {
        state.withLock { value in
            value.wake=nil
            return !value.cancelled
        }
    }
    func cancel(){
        let pending=state.withLock { value -> State in
            let pending=value
            value.cancelled=true
            value.wake=nil
            value.child=nil
            return pending
        }
        pending.wake?()
        if let child=pending.child {
            DispatchQueue.global(qos:.userInitiated).async {
                if child.isRunning {child.terminate()}
            }
        }
    }
    func track(_ process:Process?){
        let stop=state.withLock { value in value.child=process;return value.cancelled }
        if stop,let process,process.isRunning {process.terminate()}
    }
    func check()throws {
        if state.withLock({$0.cancelled}) {throw CancellationError()}
    }
}
