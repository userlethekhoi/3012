import SwiftUI
import QuickLook

extension ProjectFilesView {
    func inspector(_ item: ProjectEntry) -> some View {
        VStack(alignment:.leading,spacing:16) {
            icon(item).font(.system(size:44))
            Text(item.name).font(.title3.bold()).textSelection(.enabled)
            Text(item.path).font(.footnote.monospaced()).foregroundColor(.secondary).textSelection(.enabled)
            Divider()
            if !item.folder { Label(item.size,systemImage:"internaldrive") }
            Label(item.modified.formatted(),systemImage:"calendar")
            ProjectReportPanel(item:item,root:root,copy:copy).id(item)
            if !item.folder && ["db","sqlite","sqlite3","plist"].contains(item.ext) {
                ProjectDataPanel(item:item,root:root,copy:copy,saveCopy:{ data,name in
                    afterInspector {
                        perform {
                            let parent = (item.path as NSString).deletingLastPathComponent
                            let target = try ProjectFileCatalog.destination(name,in:parent,root:root)
                            try data.write(to:target,options:.withoutOverwriting)
                            workspace.onFileSavedOrChanged?()
                        }
                    }
                }) { xml in
                    afterInspector {
                        perform {
                            let target = try ProjectFileCatalog.destination(item.name+".xml",in:directory,root:root)
                            try Data(xml.utf8).write(to:target,options:.withoutOverwriting)
                            workspace.openFile(at:target)
                            dismiss()
                            openEditor()
                        }
                    }
                }.id(item)
            }
            Divider()
            VStack(alignment:.leading,spacing:0) { actions(item) }
                .buttonStyle(ProjectRowStyle())
        }.padding(18).frame(maxWidth:.infinity,alignment:.leading)
    }
}

private struct ProjectRowStyle: ButtonStyle {
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.frame(maxWidth:.infinity,minHeight:46,alignment:.leading)
            .foregroundColor(configuration.role == .destructive ? Color.red : Color.accentColor)
            .contentShape(Rectangle()).opacity(configuration.isPressed ? 0.45 : 1)
    }
}

private struct ProjectDataPanel: View {
    let item:ProjectEntry
    let root:URL
    let copy:(String)->String
    let saveCopy:(Data,String)->Void
    let export:(String)->Void
    @State private var table = ProjectFilePreview.Table()
    @State private var selected:String?
    @State private var xml:String?
    @State private var error:String?
    @State private var loading = true
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if let error { Text(error).font(.caption).foregroundColor(.secondary) }
            else if loading { ProgressView() }
            else if let xml {
                ScrollView { Text(String(xml.prefix(6000))).font(.caption.monospaced()).textSelection(.enabled) }.frame(height:190)
                NavigationLink {
                    ProjectPlistEditor(copy:copy,submit:saveCopy,xml:xml,name:(item.name as NSString).deletingPathExtension + " 2.plist")
                } label: { Label(copy("Edit plist"),systemImage:"square.and.pencil") }
                Button(copy("Edit XML copy")) { export(xml) }
            } else if table.names.isEmpty { Text(copy("No results")) }
            else {
                Menu {
                    ForEach(table.names,id:\.self) { name in Button(name) { selected = name } }
                } label: { Label(selected ?? table.names.first ?? "SQLite",systemImage:"tablecells") }
                Text(copy("Read only") + " · \(table.rows.count)/100").font(.caption).foregroundColor(.secondary)
                ScrollView([.horizontal,.vertical]) {
                    LazyVStack(alignment:.leading,spacing:8) {
                        cells(table.columns).font(.caption.bold())
                        ForEach(table.rows.indices,id:\.self) { index in
                            cells(table.rows[index]).font(.caption.monospaced())
                        }
                    }
                }.frame(height:180)
            }
        }
        .task(id:selected) {
            loading = true
            let key = selected
            let entry = item, base = root
            do {
                let value = try await Task.detached(priority:.userInitiated) { () throws -> (String?,ProjectFilePreview.Table) in
                    let url = try ProjectFileCatalog.checked(entry,root:base)
                    if entry.ext == "plist" { return (try ProjectFilePreview.xml(url),.init()) }
                    return (nil,try ProjectFilePreview.table(url,selected:key))
                }.value
                guard !Task.isCancelled else { return }
                xml = value.0
                table = value.1
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }

    func cells(_ fields:[String]) -> some View {
        HStack(spacing:10) {
            ForEach(fields.indices,id:\.self) { idx in
                Text(fields[idx]).lineLimit(2).frame(width:132,alignment:.leading).textSelection(.enabled)
            }
        }
    }
}

struct ProjectPreviewSheet: View {
    let url: URL
    let close: String
    @Environment(\.dismiss) var dismiss
    static func supports(_ url:URL) -> Bool { QLPreviewController.canPreview(url as NSURL) }
    var body: some View {
        CompatibleNavigationContainer {
            ProjectQuickLook(url:url).navigationTitle(url.lastPathComponent).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button(close) { dismiss() } } }
        }
    }
}

private struct ProjectQuickLook: UIViewControllerRepresentable {
    let url: URL
    class Source: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ url:URL) { self.url = url }
        func numberOfPreviewItems(in controller:QLPreviewController) -> Int { 1 }
        func previewController(_ controller:QLPreviewController, previewItemAt index:Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context:Context) -> QLPreviewController {
        let vc = QLPreviewController()
        vc.dataSource = context.coordinator
        return vc
    }
    func updateUIViewController(_ controller:QLPreviewController,context:Context) {}
}
