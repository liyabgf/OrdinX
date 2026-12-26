import SwiftUI

// No Desk, catalogue paths, settings or executable actions in this process.
struct ClassicRail:View {
    @ObservedObject var client:ProjectClient
    let frame:ProjectFrame
    @ViewState private var expanded=true
    var body:some View {
        VStack(alignment:.leading,spacing:16){
            HStack{
                if expanded {Text("OrdinX").font(.title3.bold());Spacer()}
                Button{expanded.toggle()}label:{Image(systemName:"sidebar.left")}
                    .help(expanded ? "收起导航":"展开导航")
            }
            if expanded {
                ScrollView{
                    VStack(alignment:.leading,spacing:14){
                        Label("对话",systemImage:"bubble.left").fontWeight(.semibold)
                        Text(verbatim:frame.title).lineLimit(2).foregroundStyle(.secondary)
                        Divider()
                        Text("切换对话").font(.caption).foregroundStyle(.secondary)
                        ForEach(frame.choices){choice in
                            Button{client.open(choice.id)}label:{
                                Label{Text(verbatim:choice.label).lineLimit(2)}icon:{
                                    Image(systemName:choice.kind == .blank ? "square.and.pencil":choice.kind == .running ? "hourglass":"bubble.left")
                                }
                            }.help(choice.label)
                            .disabled(frame.navigationIssue != nil || !client.editor.canLeave || client.paper != nil)
                        }
                        if client.paper != nil {Text("请先关闭同写，再切换对话。").font(.caption)}
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                Text("项目模型、权限与任务请从菜单栏 OX 打开。")
                    .font(.caption).foregroundStyle(.secondary)
            }else{Spacer()}
        }.buttonStyle(.plain).padding(expanded ? 15:10)
            .frame(width:expanded ? expandedNavigationWidth:collapsedNavigationWidth)
            .foregroundStyle(ink).background(mist.opacity(0.45))
    }
}

struct ClassicMessage:View {
    let row:ProjectFrame.Row
    var body:some View {
        if row.who=="我" {ClassicBubble(text:row.body){EmptyView()}}
        else if row.who=="OrdinX" {
            VStack(alignment:.leading,spacing:10){
                ClassicHeading()
                ReplyView(row.body)
                CopyTextButton(text:row.body)
            }
        }else{
            Text(verbatim:row.who).font(.headline)
            SelectableText(row.body)
        }
    }
}
