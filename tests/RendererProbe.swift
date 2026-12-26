import SwiftUI

@MainActor extension Renderer {
    func verifyReturnPath(_ update:PanelFrame){
        let chat=update.chat!
        if chat.full && draft.isEmpty {
            precondition(update.values["light"]=="32" && !chat.running)
            edit("after-revoke")
            set("light","33")
        }else if !chat.full && !draft.isEmpty && sending==nil {
            precondition(draft=="after-revoke" && bound != chat.offer && chat.transcript.contains("template-ok"))
            submit(chat)
            precondition(sending==nil)
            bound=chat.offer
            submit(chat)
            precondition(sending != nil)
        }else if !chat.running && chat.transcript.contains("continued") && update.values["light"]=="33" {
            precondition(draft.isEmpty && sending==nil && !chat.full)
            set("light","34")
        }
    }
}
