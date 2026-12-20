import SwiftUI
import Network
import Darwin

private final class DAVSession {
    private let queue = DispatchQueue(label:"3012.files.dav",qos:.utility)
    private let listener:NWListener
    private let dav:ProjectDAV
    private var peers:[ObjectIdentifier:NWConnection] = [:]
    private let alive = DispatchWorkItem {}
    private let notify:(String)->Void

    init(_ dav:ProjectDAV,notify:@escaping(String)->Void) throws {
        self.dav = dav
        self.notify = notify
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        params.includePeerToPeer = false
        listener = try NWListener(using:params,on:.any)
    }

    func start() {
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.alive.isCancelled else { return }
            switch state {
            case .ready:
                if let ip = Self.address(), let port = self.listener.port { self.notify("http://\(ip):\(port.rawValue)/") }
                else { self.notify(""); self.stop() }
            case .failed, .waiting: self.notify(""); self.stop()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] peer in
            guard let self, !self.alive.isCancelled, self.peers.count < 4 else { peer.cancel(); return }
            let id = ObjectIdentifier(peer)
            self.peers[id] = peer
            peer.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.peers.removeValue(forKey:id)?.cancel()
                default: break
                }
            }
            peer.start(queue:self.queue)
            self.queue.asyncAfter(deadline:.now()+30) { [weak peer] in peer?.cancel() }
            self.receive(peer,NSMutableData(),nil)
        }
        listener.start(queue:queue)
        queue.asyncAfter(deadline:.now()+600) { [weak self] in
            guard let self, !self.alive.isCancelled else { return }
            self.notify(""); self.stop()
        }
    }

    private func receive(_ peer:NWConnection,_ previous:NSMutableData,_ expected:Int?) {
        peer.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] chunk,_,done,error in
            guard let self, !self.alive.isCancelled, error == nil, let chunk, !chunk.isEmpty else { peer.cancel(); return }
            previous.append(chunk)
            if previous.length > ProjectDAV.limit + 16388 { peer.cancel(); return }
            if let expected, previous.length < expected {
                if done { peer.cancel() } else { self.receive(peer,previous,expected) }
                return
            }
            let data = previous as Data
            if let reply = self.dav.handle(data,active:{ !self.alive.isCancelled }) {
                guard !self.alive.isCancelled else { peer.cancel(); return }
                peer.send(content:reply,completion:.contentProcessed { _ in peer.cancel() })
            } else if !done {
                var total:Int?
                if let marker = data.range(of:ProjectDAV.end) {
                    let head = String(decoding:data[..<marker.lowerBound],as:UTF8.self).lowercased()
                    if let line = head.components(separatedBy:"\r\n").first(where:{ $0.hasPrefix("content-length:") }),
                       let n = Int(line.dropFirst(15).trimmingCharacters(in:.whitespaces)) { total = marker.upperBound+n }
                    if head.contains("expect: 100-continue") {
                        peer.send(content:Data("HTTP/1.1 100 Continue\r\n\r\n".utf8),completion:.idempotent)
                    }
                }
                self.receive(peer,previous,total)
            } else { peer.cancel() }
        }
    }

    func stop() {
        alive.cancel()
        listener.cancel()
        queue.async { [self] in
            for peer in peers.values { peer.cancel() }
            peers.removeAll()
        }
    }

    private static func address() -> String? {
        var head:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        var current:UnsafeMutablePointer<ifaddrs>? = head
        while let node = current {
            let item = node.pointee
            current = item.ifa_next
            guard String(cString:item.ifa_name) == "en0", let addr = item.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating:0,count:Int(NI_MAXHOST))
            if getnameinfo(addr,socklen_t(addr.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST) == 0 {
                return String(cString:host)
            }
        }
        return nil
    }
}

struct ProjectDAVPanel:View {
    let root:URL
    let folder:String
    let copy:(String)->String
    let refresh:()->Void
    @State private var session:DAVSession?
    @State private var address = ""
    @State private var password = ""
    @State private var writable = false
    @State private var failure:String?
    @State private var generation = UUID()
    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scene

    var body:some View {
        CompatibleNavigationContainer {
            Form {
                Section {
                    Label(folder,systemImage:"folder")
                    Toggle(copy("Allow new files"),isOn:$writable).disabled(session != nil)
                } footer: { Text(copy("Trusted Wi-Fi only") + " · 16 MiB · 10 min") }
                if let failure { Text(failure).foregroundColor(.red) }
                if session == nil {
                    Button(copy("Start")) { start() }.disabled(scene != .active)
                } else {
                    if address.isEmpty { ProgressView() }
                    else {
                        Text(address).textSelection(.enabled)
                        Text(copy("Username")+" · 3012")
                        Text(password).font(.body.monospaced()).textSelection(.enabled)
                    }
                    Button(copy("Stop"),role:.destructive) { stop() }
                }
            }.navigationTitle("WebDAV")
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button(copy("Close")) { dismiss() } } }
                .onChange(of:scene) { if $0 != .active { stop() } }
                .onDisappear { stop() }
        }
    }
    func start() {
        do {
            let url = try ProjectFileCatalog.resolve(folder,root:root)
            guard try ProjectFileCatalog.entry(url,path:folder).folder else { throw CocoaError(.fileReadUnknown) }
            let key = UUID()
            generation = key
            failure = nil
            password = String(UUID().uuidString.replacingOccurrences(of:"-",with:"").prefix(20))
            let dav = ProjectDAV(root:root,folder:folder,token:password,writable:writable)
            session = try DAVSession(dav) { value in
                DispatchQueue.main.async {
                    guard key == generation else { return }
                    if value.isEmpty { stop(); failure = copy("Stopped") }
                    else { address = value }
                }
            }
            session?.start()
        } catch { failure = error.localizedDescription }
    }
    func stop() {
        generation = UUID()
        session?.stop()
        session = nil
        address = ""; password = ""
        refresh()
    }
}
