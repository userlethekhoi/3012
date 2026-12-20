import SwiftUI

struct ProjectBatchRename:View {
    let items:[ProjectEntry]
    let copy:(String)->String
    let submit:([String])->Void
    @Environment(\.dismiss) var dismiss
    @State private var stem = ""
    private var names:[String] {
        items.enumerated().map { index,item in
            let suffix = item.folder || item.ext.isEmpty ? "" : "." + (item.name as NSString).pathExtension
            return stem.trimmingCharacters(in:.whitespacesAndNewlines) + String(format:"-%03d",index+1) + suffix
        }
    }
    var body:some View {
        let preview = names
        return CompatibleNavigationContainer {
            List {
                Section(copy("Name")) {
                    TextField("File-001",text:$stem).autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                Section(copy("Preview")) {
                    ForEach(items.indices,id:\.self) { index in
                        VStack(alignment:.leading,spacing:4) {
                            Text(items[index].path).font(.caption).foregroundColor(.secondary)
                            Text(preview[index]).font(.body.monospaced())
                        }
                    }
                }
            }.navigationTitle(copy("Rename")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) { Button(copy("Cancel")) { dismiss() } }
                    ToolbarItem(placement:.confirmationAction) {
                        Button(copy("Rename")) { submit(preview) }
                            .disabled(stem.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || stem.contains("/") || stem.contains("\\"))
                    }
                }
        }
    }
}

extension ProjectFilesView {
    func renameBatch(_ items:[ProjectEntry],names:[String]) {
        prompt = nil
        perform {
            guard items.count == names.count else { throw CocoaError(.fileWriteUnknown) }
            try await prepareMutation(items)
            let tasks = try zip(items,names).map { item, name -> (ProjectEntry,String,String) in
                let parent = (item.path as NSString).deletingLastPathComponent
                if name != item.name { _ = try ProjectFileCatalog.destination(name,in:parent,root:root) }
                return (item,name,try ProjectFileCatalog.child(name,in:parent))
            }
            for (item,name,next) in tasks where name != item.name {
                let url = try ProjectFileCatalog.checked(item,root:root)
                guard workspace.renameItem(at:url,to:name) else { throw CocoaError(.fileWriteUnknown) }
                updatePins(item,to:next)
            }
        }
    }
}
