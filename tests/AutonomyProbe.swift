import SwiftUI
@main struct AutonomyProbe {
    @MainActor static func main() throws {
        let desk=Desk()
        let rooms=Rooms(desk)
        let space=rooms.space
        let p=Provider(address:"http://127.0.0.1:1",model:"test",anonymous:true)
        desk.provider=p
        try space.keep(p,nickname:"test")
        precondition(desk.agentGrant == nil)
        let to=try Recipient(p)
        try space.setAgentAccess(to,enabled:true)
        let old=desk.agentGrant
        precondition(old != nil)
        try space.saveCharter("independent")
        let later=Space(space.folder)
        precondition(later.autonomy.charter=="independent" && later.grantForSpace(p)==old)
        desk.temporary=true
        precondition(desk.agentGrant==nil)
        desk.temporary=false
        desk.background=true
        precondition(desk.agentGrant==nil)
        desk.background=false
        var other=p
        other.model="changed"
        precondition(space.grantForSpace(other)==nil)
        try space.setAgentAccess(to,enabled:false)
        precondition(desk.agentGrant==nil)
        try space.setAgentAccess(to,enabled:true)
        precondition(desk.agentGrant != old)
        let empty=try space.agentControl("list")
        precondition(empty["head"] as? Int == 0)
        try space.forget(space.profiles[0])
        precondition(desk.agentGrant==nil && space.autonomy.grants.isEmpty)
        print("PASS profile binding, temporary/background isolation, relaunch, revocation, removal")
    }
}
