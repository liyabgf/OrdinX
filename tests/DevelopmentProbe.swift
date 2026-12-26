import SwiftUI
@main struct DevelopmentProbe {
 @MainActor static func main()async throws{
    let app=NSApplication.shared
    _=app.setActivationPolicy(.prohibited)
    let classic=Desk(),rooms=Rooms(classic)
    rooms.startAgent(.safe)
    let host=OwnerHost(rooms:rooms)
    let d=rooms.directDesk
    d.provider=Provider(address:"http://127.0.0.1:"+CommandLine.arguments[1],model:"demo")
    precondition(!classic.computerEnabled && !d.computerEnabled)
    for name in ["off","on","again"] {
        if name=="on" {try d.allowFullAccess(for:Recipient(d.provider))}else{d.revokeFullAccess()}
        precondition(classic.computerEnabled == (name=="on"))
        d.editDirect(name)
        try d.submitDirect(d.directTarget)
        while d.locked {try await Task.sleep(for:.milliseconds(40))}
        print(name,d.messages.last?.body ?? "-",d.error ?? "");fflush(stdout)
        precondition(d.messages.last?.body=="passed")
    }
    try d.allowFullAccess(for:Recipient(d.provider))
    d.provider=Provider()
    precondition(d.computerEnabled)
    classic.revokeFullAccess()
    precondition(!d.computerEnabled)
    // Dock shows Tasks only before loading the catalogue.
    precondition(rooms.classicDeferred)
    precondition(!host.applicationShouldHandleReopen(app,hasVisibleWindows:false))
    precondition(app.windows.contains{$0.title=="智能体 · 任务"} && !app.windows.contains{$0.title=="和我说话"})
    host.talk()
    precondition(app.windows.contains{$0.title=="和我说话"})
    precondition(!host.applicationShouldHandleReopen(app,hasVisibleWindows:true))
    precondition(app.windows.filter{$0.title=="智能体 · 任务"}.count==1)
    try await rooms.activateProjects(openLast:false)
    precondition(!rooms.classicDeferred)
    print("Dock reopen / direct / Dock reopen OK")
 }
}
