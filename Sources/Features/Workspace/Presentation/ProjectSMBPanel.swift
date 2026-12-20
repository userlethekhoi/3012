import SwiftUI
import SMBClient

struct ProjectSMBPanel:View {
    let root:URL
    let folder:String
    let upload:ProjectEntry?
    let copy:(String)->String
    let current:()->Bool
    let changed:()->Void
    @Environment(\.dismiss) var dismiss
    @State private var host = ""
    @State private var share = ""
    @State private var user = ""
    @State private var password = ""
    @State private var domain = ""
    @State private var path = ""
    @State private var items:[File] = []
    @State private var connected = false
    @State private var busy = false
    @State private var message:String?
    @State private var pending:File?
    @State private var sending = false
    @State private var job:Task<Void,Never>?

    var body:some View {
        CompatibleNavigationContainer {
            Form {
                if !connected {
                    Section("SMB · TCP 445") {
                        TextField("NAS.local",text:$host)
                        TextField(copy("Share name"),text:$share)
                        TextField(copy("Username"),text:$user)
                        SecureField(copy("Password"),text:$password)
                        TextField("Domain",text:$domain)
                    }.textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(copy("Connect")) { request("") }
                        .disabled(host.isEmpty || user.isEmpty || !valid(share) || host.contains("/") || host.contains("\\"))
                } else {
                    Section {
                        Text("smb://\(host)/\(share)/\(path)").font(.caption.monospaced())
                        if !path.isEmpty {
                            Button { request((path as NSString).deletingLastPathComponent) } label: { Label(copy("Up"),systemImage:"arrow.up") }
                        }
                        if let upload {
                            Button { sending = true } label: { Label(upload.name,systemImage:"square.and.arrow.up") }
                        }
                        Button(copy("Refresh")) { request(path) }
                        Button(copy("Disconnect")) { connected = false; password = ""; items = []; message = nil }
                    }
                }
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote).textSelection(.enabled) }
                if connected {
                    ForEach(items,id:\.self) { file in
                        Button {
                            if file.isDirectory { request(child(file.name)) }
                            else { pending = file }
                        } label: {
                            HStack {
                                Label(file.name,systemImage:file.isDirectory ? "folder" : "arrow.down.doc")
                                Spacer()
                                if !file.isDirectory {
                                    Text(ByteCountFormatter.string(fromByteCount:Int64(clamping:file.size),countStyle:.file))
                                        .font(.caption).foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }
            }.disabled(busy).navigationTitle("SMB").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button(copy("Close")) { dismiss() } } }
                .confirmationDialog(copy("Download"),isPresented:Binding(get:{pending != nil},set:{if !$0 {pending = nil}}),titleVisibility:.visible,presenting:pending) { file in
                    Button(file.name) { request(path,receive:file) }
                } message: { file in Text("/"+folder+"/"+file.name) }
                .alert(copy("Upload"),isPresented:$sending) {
                    Button(copy("Upload")) { request(path,send:true) }
                    Button(copy("Cancel"),role:.cancel) {}
                } message: { Text(upload?.name ?? "") }
                .onDisappear { job?.cancel(); password = "" }
        }
    }

    func valid(_ name:String) -> Bool {
        !name.contains(":") && !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) && (try? ProjectFileCatalog.child(name,in:"")) != nil
    }
    func child(_ name:String) -> String { path.isEmpty ? name : path + "/" + name }

    func request(_ next:String,receive:File? = nil,send:Bool = false) {
        guard current(), !busy else { return }
        busy = true; message = nil
        job = Task { @MainActor in
            defer { busy = false }
            let client = SMBClient(host:host)
            do {
                try await client.login(username:user,password:password,domain:domain.isEmpty ? nil : domain,requireSigning:true)
                defer { Task { _ = try? await client.logoff() } }
                try Task.checkCancellation()
                try await client.connectShare(share)
                guard current(), !Task.isCancelled else { return }
                if let file = receive {
                    guard file.size <= 512*1024*1024 else { throw CocoaError(.fileReadTooLarge) }
                    let target = try ProjectFileCatalog.destination(file.name,in:folder,root:root)
                    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at:temp) }
                    let remote = child(file.name)
                    let before = try await client.fileStat(path:remote)
                    guard !before.isDirectory, before.size == file.size, before.lastWriteTime == file.lastWriteTime else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    try await Self.download(client,remote,file.size,temp)
                    let after = try await client.fileStat(path:remote)
                    guard before.size == after.size, before.lastWriteTime == after.lastWriteTime,
                          before.creationTime == after.creationTime else { throw CocoaError(.fileReadUnknown) }
                    guard current(), !Task.isCancelled,
                          try ProjectFileCatalog.destination(file.name,in:folder,root:root) == target else { return }
                    try TextFileTransaction.moveWithoutReplacing(from:temp,to:target)
                    changed()
                    message = "✓ " + file.name
                } else if send, let upload {
                    guard valid(upload.name), !upload.folder else { throw CocoaError(.fileReadNoPermission) }
                    let base = root
                    let stage = try await Task.detached { try ProjectFileCatalog.stage([upload],root:base,archive:false) }.value
                    defer { try? FileManager.default.removeItem(at:stage) }
                    guard current(), !Task.isCancelled else { return }
                    guard !(try await client.existFile(path:child(upload.name))) else { throw CocoaError(.fileWriteFileExists) }
                    guard current(), !Task.isCancelled else { return }
                    try await client.upload(localPath:stage.appendingPathComponent("payload/"+upload.name),remotePath:child(upload.name))
                    message = "✓ " + upload.name
                }
                let list = try await client.listDirectory(path:next)
                try Task.checkCancellation()
                guard current() else { return }
                items = list.filter { valid($0.name) && !$0.isSystem }.sorted {
                    $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                }
                connected = true
                path = next
            } catch { message = error.localizedDescription }
        }
    }

    private static func download(_ client:SMBClient,_ path:String,_ size:UInt64,_ url:URL) async throws {
        let reader = client.fileReader(path:path)
        try Data().write(to:url,options:.withoutOverwriting)
        let output = try FileHandle(forWritingTo:url)
        defer { try? output.close() }
        var offset:UInt64 = 0
        do {
            guard try await reader.fileSize == size else { throw CocoaError(.fileReadUnknown) }
            while offset < size {
                try Task.checkCancellation()
                let chunk = try await reader.read(offset:offset,length:UInt32(min(65536,size-offset)))
                guard !chunk.isEmpty, chunk.count <= size-offset else { throw CocoaError(.fileReadCorruptFile) }
                try output.write(contentsOf:chunk)
                offset += UInt64(chunk.count)
            }
        } catch { try? await reader.close(); throw error }
        try await reader.close()
    }
}
