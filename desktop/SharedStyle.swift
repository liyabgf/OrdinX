import SwiftUI
import UniformTypeIdentifiers

typealias ViewState<Value> = SwiftUI.State<Value>

let ink=Color(red:0.13,green:0.19,blue:0.25)
let amber=Color(red:1,green:0.66,blue:0.09)
let mist=Color(red:0.89,green:0.93,blue:0.95)
let readableColumn:CGFloat=1080
let expandedNavigationWidth:CGFloat=210
let collapsedNavigationWidth:CGFloat=44
extension View {
    func silver(_ radius:CGFloat=14)->some View{
        background(LinearGradient(colors:[.white.opacity(0.92),Color(red:0.91,green:0.93,blue:0.95)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:radius))
        .overlay(RoundedRectangle(cornerRadius:radius).stroke(.white.opacity(0.92)))
        .shadow(color:ink.opacity(0.11),radius:6,x:2,y:4)
    }
}
struct GridPaper:View{
    var body:some View{
        Canvas{context,size in
            var dots=Path()
            for x in stride(from:8.0,to:size.width,by:17) {
                for y in stride(from:8.0,to:size.height,by:17){
                    dots.addEllipse(in:CGRect(x:x,y:y,width:1.5,height:1.5))
                }
            }
            context.fill(dots,with:.color(ink.opacity(0.12)))
        }.accessibilityHidden(true)
    }
}

struct Mark:View{
    var size:CGFloat=38
    static let badge=Bundle.main.url(forResource:"Badge",withExtension:"png").flatMap{NSImage(contentsOf:$0)} ?? NSImage(size:NSSize(width:32,height:32))
    var body:some View{
        Image(nsImage:Self.badge).renderingMode(.original).resizable().scaledToFit().padding(size*0.14)
            .frame(width:size,height:size).silver(size/2).accessibilityHidden(true)
    }
}

struct ClassicBubble<Attachments:View>:View {
    let text:String
    @ViewBuilder let attachments:Attachments
    var body:some View {
        HStack{
            Spacer(minLength:20)
            VStack(alignment:.leading,spacing:8){
                attachments
                SelectableText(text,font:.systemFont(ofSize:15),lineSpacing:4)
                HStack{Spacer();CopyTextButton(text:text)}
            }.padding(13)
                .background(Color(red:0.84,green:0.9,blue:0.91),in:RoundedRectangle(cornerRadius:15))
        }
    }
}
struct ClassicHeading:View {
    var body:some View {HStack{Mark(size:25);Text("OrdinX").fontWeight(.semibold)}}
}
