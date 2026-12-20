import Foundation

struct ProjectDAV:Sendable {
    let root:URL
    let folder:String
    let token:String
    let writable:Bool
    private let identity:UInt64?

    init(root:URL,folder:String,token:String,writable:Bool) {
        self.root = root
        self.folder = folder
        self.token = token
        self.writable = writable
        if let url = try? ProjectFileCatalog.resolve(folder,root:root),
           let entry = try? ProjectFileCatalog.entry(url,path:folder), entry.folder {
            identity = entry.inode
        } else { identity = nil }
    }

    static let limit = 16*1024*1024
    static let end = Data("\r\n\r\n".utf8)
    static let verbs = "OPTIONS, PROPFIND, GET, HEAD, PUT, MKCOL"

    func response(_ status:String,_ body:Data = Data(),_ headers:String = "",length:Int? = nil) -> Data {
        Data("HTTP/1.1 \(status)\r\nConnection: close\r\nDAV: 1\r\nCache-Control: no-store\r\nContent-Length: \(length ?? body.count)\r\n\(headers)\r\n".utf8) + body
    }

    // nil means the caller must receive more bytes before dispatching.
    func handle(_ data:Data,active:()->Bool = {true}) -> Data? {
        guard let marker = data.range(of:Self.end) else { return data.count > 16384 ? response("431 Too Large") : nil }
        guard marker.lowerBound <= 16384, let head = String(data:data[..<marker.lowerBound],encoding:.utf8) else { return response("400 Bad Request") }
        let lines = head.components(separatedBy:"\r\n")
        let first = lines[0].split(separator:" ")
        guard first.count == 3 else { return response("400 Bad Request") }
        var fields:[String:String] = [:]
        for line in lines.dropFirst() {
            let pair = line.split(separator:":",maxSplits:1,omittingEmptySubsequences:false)
            guard pair.count == 2, fields[pair[0].lowercased()] == nil else { return response("400 Bad Request") }
            fields[pair[0].lowercased()] = pair[1].trimmingCharacters(in:.whitespaces)
        }
        guard fields["authorization"] == "Basic " + Data("3012:\(token)".utf8).base64EncodedString() else {
            return response("401 Unauthorized",Data(),"WWW-Authenticate: Basic realm=\"3012\"\r\n")
        }
        guard fields["transfer-encoding"] == nil, fields["origin"] == nil, active(),
              let length = Int(fields["content-length"] ?? "0"), (0...Self.limit).contains(length) else { return response("403 Forbidden") }
        guard first[0] == "PUT" || length <= 65536 else { return response("413 Too Large") }
        if first[0] == "PUT" && !writable { return response("403 Forbidden") }
        guard data.count >= marker.upperBound + length else { return nil }
        guard data.count == marker.upperBound + length, first[1].first == "/",
              let decoded = first[1].removingPercentEncoding else { return response("400 Bad Request") }
        let relative = decoded.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        let parts = relative.split(separator:"/")
        guard parts.count <= 64, !parts.contains(where:{ $0.hasPrefix(".") }), !relative.contains("\\"),
              !relative.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return response("403 Forbidden") }
        let path = [folder,relative].filter { !$0.isEmpty }.joined(separator:"/")
        do {
            guard !folder.isEmpty, let identity else { return response("403 Forbidden") }
            let shared = try ProjectFileCatalog.resolve(folder,root:root)
            let directory = try ProjectFileCatalog.entry(shared,path:folder)
            guard directory.folder, directory.inode == identity else { return response("410 Gone") }
            let target = try ProjectFileCatalog.resolve(path,root:root)
            switch first[0] {
            case "OPTIONS": return response("200 OK",Data(),"Allow: \(writable ? Self.verbs : "OPTIONS, PROPFIND, GET, HEAD")\r\n")
            case "PUT","MKCOL":
                guard fields["content-range"] == nil, first[0] != "MKCOL" || length == 0 else { return response("400 Bad Request") }
                guard writable, !relative.isEmpty, active() else { return response("403 Forbidden") }
                guard !FileManager.default.fileExists(atPath:target.path) else { return response("412 Precondition Failed") }
                if first[0] == "MKCOL" {
                    try FileManager.default.createDirectory(at:target,withIntermediateDirectories:false)
                } else {
                    guard fields["content-length"] != nil else { return response("411 Length Required") }
                    try data.suffix(length).write(to:target,options:.withoutOverwriting)
                }
                return response("201 Created")
            case "GET","HEAD":
                let item = try ProjectFileCatalog.entry(target,path:path)
                guard !item.folder, item.bytes <= Self.limit else { return response("413 Too Large") }
                let headers = "Content-Type: application/octet-stream\r\nContent-Disposition: attachment\r\n"
                if first[0] == "HEAD" { return response("200 OK",Data(),headers,length:Int(item.bytes)) }
                let fd = try FileHandle(forReadingFrom:target)
                defer { try? fd.close() }
                let bytes = try fd.read(upToCount:Self.limit+1) ?? Data()
                _ = try ProjectFileCatalog.checked(item,root:root)
                guard bytes.count == item.bytes, active() else { return response("409 Conflict") }
                return response("200 OK",bytes,headers)
            case "PROPFIND":
                let item = try ProjectFileCatalog.entry(target,path:path)
                var entries = [item]
                if item.folder && fields["depth"] != "0" {
                    let page = try ProjectFileCatalog.list(root:root,directory:path,query:"",hidden:false,storage:false,order:.name)
                    guard page.entries.count <= 2000 else { return response("507 Insufficient Storage") }
                    entries += page.entries
                }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier:"en_US_POSIX")
                formatter.timeZone = TimeZone(secondsFromGMT:0)
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
                var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">"
                for entry in entries {
                    let sub = String(entry.path.dropFirst(folder.count))
                    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"/-_.~"))
                    guard let encoded = sub.addingPercentEncoding(withAllowedCharacters:safe) else { continue }
                    let href = encoded + (entry.folder ? "/" : "")
                    let type = entry.folder ? "<D:collection/>" : ""
                    xml += "<D:response><D:href>\(href)</D:href><D:propstat><D:prop><D:resourcetype>\(type)</D:resourcetype><D:getcontentlength>\(entry.folder ? 0 : entry.bytes)</D:getcontentlength><D:getlastmodified>\(formatter.string(from:entry.modified))</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
                }
                xml += "</D:multistatus>"
                return response("207 Multi-Status",Data(xml.utf8),"Content-Type: application/xml; charset=utf-8\r\n")
            default: return response("405 Method Not Allowed")
            }
        } catch { return response("404 Not Found") }
    }
}
