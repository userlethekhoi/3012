import SwiftUI

struct ProjectReportPanel:View {
    let item:ProjectEntry
    let root:URL
    let copy:(String)->String
    @State private var lines:[String]?
    @State private var failure:String?
    @State private var contents = false
    @State private var generation = 0
    @State private var search = ""

    private var filtered:[String] {
        (lines ?? []).filter { search.isEmpty || $0.localizedStandardContains(search) }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if !item.folder {
                Button("SHA-256") { contents = false; generation += 1 }
            }
            if item.folder || ["ipa","zip","jar","epub","docx","xlsx","pptx","vsix"].contains(item.ext) {
                Button(copy(item.folder ? "Storage" : "Archive contents")) { contents = true; generation += 1 }
            }
            if let failure { Text(failure).font(.caption).foregroundColor(.secondary) }
            else if let lines {
                if contents {
                    TextField(copy("Filter"),text:$search).textFieldStyle(.roundedBorder)
                    let values = filtered
                    if values.isEmpty { Text(copy("No results")).foregroundColor(.secondary) }
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:10) {
                            ForEach(values.indices,id:\.self) { i in
                                Text(values[i]).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        }
                    }.frame(maxHeight:220)
                } else if let digest = lines.first {
                    Text(digest).font(.caption.monospaced()).textSelection(.enabled)
                    Button(copy("Copy")) { UIPasteboard.general.string = digest }
                }
            } else if generation > 0 { ProgressView() }
        }.task(id:generation) {
            guard generation > 0 else { return }
            lines = nil
            failure = nil
            search = ""
            let entry = item, base = root, listing = contents
            let job = Task.detached(priority:.userInitiated) {
                try ProjectFileReport.generate(entry,root:base,contents:listing)
            }
            do {
                let output = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
                if !Task.isCancelled { lines = output }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}
