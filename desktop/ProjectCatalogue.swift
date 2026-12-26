import Foundation

struct ProjectCatalogue:Sendable {
    let entries:Result<Library?,Problem>
    let shortcuts:Result<[WorkspaceShortcut],Problem>
    static func shortcuts(_ storage:URL)->Result<[WorkspaceShortcut],Problem> {
        let index=storage.appendingPathComponent("workspace-shortcuts.json")
        guard FileManager.default.fileExists(atPath:index.path) else{return .success([])}
        do{return .success(try JSONDecoder().decode([WorkspaceShortcut].self,from:Data(contentsOf:index)))}
        catch{return .failure(Problem("无法读取工作空间入口，已保留原始记录。"))}
    }
    init(_ storage:URL){
        shortcuts=Self.shortcuts(storage)
        let index=storage.appendingPathComponent("library.json")
        guard FileManager.default.fileExists(atPath:index.path) else{entries = .success(nil);return}
        do{entries = .success(try JSONDecoder().decode(Library.self,from:Data(contentsOf:index)))}
        catch{entries = .failure(Problem("对话索引无法读取。已保留原文件，请检查资料库。"))}
    }
    func last(_ openLast:Bool)->Place? {
        guard openLast,let library=try? entries.get(),(library.unsent ?? "").isEmpty else{return nil}
        return library.places.first
    }
}
