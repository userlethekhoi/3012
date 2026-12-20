import SwiftUI

struct PythonEnvironmentSheet: View {
    @ObservedObject var ssh: SSHWorkspaceService
    let root: URL
    let epoch: UInt64
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var suggested = [String]()
    @State private var selected = Set<String>()
    @State private var pending = [String]()
    @State private var removing = false
    @State private var confirm = false
    @State private var running = false
    @State private var output = ""
    @State private var installed = ""
    private var packages: [String] {
        var list = selected
        let manual = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if !manual.isEmpty { list.insert(manual) }
        return list.sorted()
    }
    var body: some View {
        NavigationView {
            Form {
                Section {
                    Label(ssh.connectedProfile?.host ?? "SSH",systemImage:"server.rack")
                    Label(root.lastPathComponent,systemImage:"folder")
                    TextField("pyTelegramBotAPI==4.26.0",text:$input)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if !suggested.isEmpty {
                        DisclosureGroup("requirements.txt · pyproject.toml") {
                            ForEach(suggested,id:\.self) { spec in
                                Button {
                                    if !selected.insert(spec).inserted { selected.remove(spec) }
                                } label: {
                                    Label(spec,systemImage:PythonRequirements.valid(spec) ? (selected.contains(spec) ? "checkmark.circle.fill" : "circle") : "exclamationmark.triangle")
                                }.disabled(!PythonRequirements.valid(spec))
                            }
                        }
                    }
                    Button("pip install · \(packages.count)") { ask(packages,false) }
                        .disabled(packages.isEmpty || packages.count > 100 || !packages.allSatisfy(PythonRequirements.valid))
                    Button("pip uninstall",role:.destructive) { ask([input],true) }
                        .disabled(!PythonRequirements.valid(input) || !selected.isEmpty || input.contains("="))
                } footer: {
                    Text("SSH · venv · PyPI · wheels")
                }
                if running { ProgressView() }
                if !output.isEmpty { Text(output).textSelection(.enabled) }
                Section {
                    Button("pip list") { execute([],false) }
                    Text(installed).font(.system(.footnote,design:.monospaced)).textSelection(.enabled)
                }
            }
            .disabled(running || epoch != ssh.connectionEpoch)
            .navigationTitle("Python · \(root.lastPathComponent)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L10n.tr("Đóng","Close")) { dismiss() } }
            .confirmationDialog((removing ? "pip uninstall" : "pip install") + " · " + (ssh.connectedProfile?.host ?? "SSH"),isPresented:$confirm,titleVisibility:.visible) {
                Button(removing ? "Uninstall" : "Install", role: removing ? .destructive : nil) { execute(pending,removing) }
            } message: { Text(pending.joined(separator:"\n")) }
            .onChange(of:ssh.connectionEpoch) { _ in dismiss() }
            .task {
                let url = root
                suggested = await Task.detached {
                    var found = Set<String>()
                    for name in ["requirements.txt","pyproject.toml"] {
                        if let text = TextFileTransaction.readSnapshot(at:url.appendingPathComponent(name),maxBytes:131072) {
                            found.formUnion(PythonRequirements.parse(text,toml:name.hasSuffix(".toml")))
                        }
                    }
                    return Array(found.sorted().prefix(500))
                }.value
            }
        }.navigationViewStyle(.stack)
    }
    private func ask(_ list:[String], _ remove:Bool) {
        pending = list
        removing = remove
        confirm = true
    }
    private func execute(_ list:[String], _ remove:Bool) {
        running = true
        output = ""
        Task { @MainActor in
            defer { running = false }
            do {
                let result = try await ssh.managePython(list,root:root,epoch:epoch,remove:remove)
                if list.isEmpty { installed = result }
                else { output = result; installed = ""; selected.removeAll(); input = "" }
            } catch { output = error.localizedDescription }
        }
    }
}
