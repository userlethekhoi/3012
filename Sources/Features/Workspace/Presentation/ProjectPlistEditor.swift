import SwiftUI

struct ProjectPlistEditor:View {
    let copy:(String)->String
    let submit:(Data,String)->Void
    @State var xml:String
    @State var name:String
    @State private var binary = false
    @State private var failure:String?
    @State private var busy = false
    @Environment(\.dismiss) var dismiss

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            TextField(copy("Name"),text:$name).textFieldStyle(.roundedBorder)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            Picker("Plist",selection:$binary) {
                Text("XML").tag(false)
                Text("Binary").tag(true)
            }.pickerStyle(.segmented)
            if let failure { Text(failure).font(.caption).foregroundColor(.red) }
            TextEditor(text:$xml).font(.system(.footnote,design:.monospaced))
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            Button {
                busy = true
                let source = xml, format = binary
                let output = name.trimmingCharacters(in:.whitespacesAndNewlines)
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        let encoded = try await Task.detached {
                            try ProjectFilePreview.encode(source,binary:format)
                        }.value
                        dismiss()
                        submit(encoded,output.lowercased().hasSuffix(".plist") ? output : output+".plist")
                    } catch { failure = error.localizedDescription }
                }
            } label: {
                Text(copy("Save a copy")).frame(maxWidth:.infinity,minHeight:38)
            }.buttonStyle(.borderedProminent).disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }.padding().disabled(busy).navigationTitle(copy("Edit plist"))
            .navigationBarTitleDisplayMode(.inline)
    }
}
