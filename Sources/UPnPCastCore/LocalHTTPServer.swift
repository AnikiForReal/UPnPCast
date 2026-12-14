import Foundation
import Darwin

final class LocalHTTPServer {
    enum Source {
        case file(URL, mime: String)
        /// Fichier en cours d'écriture par ffmpeg : la TV peut relire une partie déjà écrite.
        /// `expectedSize` est annoncée comme taille finale (la TV exige un Content-Length).
        case growingFile(URL, mime: String, expectedSize: Int64, isComplete: () -> Bool)
    }

    private static let dlnaFlags = "DLNA.ORG_OP=01;DLNA.ORG_CI=0;" +
        "DLNA.ORG_FLAGS=01700000000000000000000000000000"

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var _running = false
    private var _source: Source?

    private(set) var port: UInt16 = 0
    var onLog: ((String) -> Void)?
    /// Appelé dès qu'un client demande le flux (la TV a bien suivi le cast).
    var onClientConnected: (() -> Void)?

    private var running: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _running
    }

    var source: Source? {
        get { lock.lock(); defer { lock.unlock() }; return _source }
        set { lock.lock(); _source = newValue; lock.unlock() }
    }

    func start() throws {
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LocalHTTPServerError.socket("création") }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = INADDR_ANY

        let bound = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            throw LocalHTTPServerError.socket("bind")
        }
        guard listen(fd, 16) == 0 else {
            close(fd)
            throw LocalHTTPServerError.socket("listen")
        }

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        port = UInt16(bigEndian: assigned.sin_port)
        lock.lock()
        listenFD = fd
        _running = true
        lock.unlock()

        let thread = Thread { [weak self] in self?.acceptLoop(fd) }
        thread.name = "UPnPCast.HTTP"
        thread.start()
    }

    func stop() {
        lock.lock()
        _running = false
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    private func acceptLoop(_ fd: Int32) {
        while running {
            let client = accept(fd, nil, nil)
            if client < 0 { continue }
            let thread = Thread { [weak self] in self?.serve(client) }
            thread.name = "UPnPCast.HTTP.client"
            thread.start()
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var timeout = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        guard let request = readRequest(fd) else { return }
        let lines = request.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else {
            _ = writeAll(fd, Data("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n".utf8))
            return
        }
        let method = parts[0].uppercased()
        guard method == "GET" || method == "HEAD" else {
            _ = writeAll(fd, Data("HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\n\r\n".utf8))
            return
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        lock.lock()
        let source = _source
        lock.unlock()

        let path = parts.count > 1 ? String(parts[1]) : "?"
        let kind: String
        switch source {
        case .file: kind = "fichier"
        case .growingFile: kind = "fichier en cours"
        case nil: kind = "aucune"
        }
        onLog?("\(method) \(path) range=\(headers["range"] ?? "-") source=\(kind)")

        onClientConnected?()

        switch source {
        case .file(let url, let mime):
            serveFile(fd: fd, url: url, mime: mime, method: method, range: headers["range"])
        case .growingFile(let url, let mime, let expectedSize, let isComplete):
            serveGrowingFile(fd: fd, url: url, mime: mime, method: method,
                             range: headers["range"], expectedSize: expectedSize,
                             isComplete: isComplete)
        case nil:
            _ = writeAll(fd, Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
        }
    }

    private func serveFile(fd: Int32, url: URL, mime: String, method: String, range: String?) {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
        var start: Int64 = 0
        var end = max(0, size - 1)
        var partial = false

        if let range, range.hasPrefix("bytes=") {
            let spec = range.dropFirst("bytes=".count)
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count > 1, bounds[0].isEmpty, let suffix = Int64(bounds[1]) {
                start = max(0, size - suffix)   // bytes=-N : N derniers octets
                partial = true
            } else if let first = bounds.first, let requestedStart = Int64(first) {
                start = requestedStart
                if bounds.count > 1, let requestedEnd = Int64(bounds[1]) {
                    end = min(requestedEnd, max(0, size - 1))
                }
                partial = true
            }
        }
        guard size > 0 else {
            _ = writeAll(fd, Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8))
            return
        }
        guard start >= 0, start <= end else {
            let header = "HTTP/1.1 416 Range Not Satisfiable\r\n" +
                "Content-Range: bytes */\(size)\r\nContent-Length: 0\r\n\r\n"
            _ = writeAll(fd, Data(header.utf8))
            return
        }

        let status = partial ? "206 Partial Content" : "200 OK"
        var header = "HTTP/1.1 \(status)\r\n"
        if partial {
            header += "Content-Range: bytes \(start)-\(end)/\(size)\r\n"
        }
        header += "Content-Length: \(end - start + 1)\r\n"
        header += "Content-Type: \(mime)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "transferMode.dlna.org: Streaming\r\n"
        header += "contentFeatures.dlna.org: http-get:*:\(mime):\(Self.dlnaFlags)\r\n"
        header += "Connection: close\r\n\r\n"
        guard writeAll(fd, Data(header.utf8)) else { return }
        if method == "HEAD" { return }

        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(start))
        var remaining = end - start + 1
        while remaining > 0 {
            let chunk = handle.readData(ofLength: Int(min(256 * 1024, remaining)))
            if chunk.isEmpty { break }
            guard writeAll(fd, chunk) else { return }
            remaining -= Int64(chunk.count)
        }
    }

    /// Sert un fichier qu'ffmpeg est encore en train d'écrire. Les requêtes Range
    /// déjà écrites sont servies depuis le disque ; au-delà, on attend l'écriture.
    private func serveGrowingFile(fd: Int32, url: URL, mime: String, method: String,
                                  range: String?, expectedSize: Int64,
                                  isComplete: () -> Bool) {
        let size = max(expectedSize, 1)
        var start: Int64 = 0
        var end = size - 1
        var partial = false
        if let range, range.hasPrefix("bytes=") {
            let spec = range.dropFirst("bytes=".count)
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
            if bounds.count > 1, bounds[0].isEmpty, let suffix = Int64(bounds[1]) {
                start = max(0, size - suffix)
                partial = true
            } else if let first = bounds.first, let requestedStart = Int64(first) {
                start = requestedStart
                if bounds.count > 1, let requestedEnd = Int64(bounds[1]) {
                    end = min(requestedEnd, size - 1)
                }
                partial = true
            }
        }
        guard start >= 0, start <= end else {
            let header = "HTTP/1.1 416 Range Not Satisfiable\r\n" +
                "Content-Range: bytes */\(size)\r\nContent-Length: 0\r\n\r\n"
            _ = writeAll(fd, Data(header.utf8))
            return
        }

        let status = partial ? "206 Partial Content" : "200 OK"
        var header = "HTTP/1.1 \(status)\r\n"
        if partial {
            header += "Content-Range: bytes \(start)-\(end)/\(size)\r\n"
        }
        header += "Content-Length: \(end - start + 1)\r\n"
        header += "Content-Type: \(mime)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "transferMode.dlna.org: Streaming\r\n"
        header += "contentFeatures.dlna.org: http-get:*:\(mime):\(Self.dlnaFlags)\r\n"
        header += "Connection: close\r\n\r\n"
        guard writeAll(fd, Data(header.utf8)) else { return }
        if method == "HEAD" { return }

        // ffmpeg peut mettre un instant à créer le fichier.
        var handle: FileHandle?
        while handle == nil {
            handle = try? FileHandle(forReadingFrom: url)
            if handle == nil {
                if isComplete() { return }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        guard let handle else { return }
        defer { try? handle.close() }
        try? handle.seek(toOffset: UInt64(start))
        var position = start
        while position <= end {
            let written = (try? FileManager.default
                .attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            if position < written {
                let want = Int(min(256 * 1024, min(end - position + 1, written - position)))
                let chunk = handle.readData(ofLength: want)
                if chunk.isEmpty { break }
                guard writeAll(fd, chunk) else {
                    onLog?("client parti à \(position) octets")
                    return
                }
                position += Int64(chunk.count)
            } else if isComplete() {
                onLog?("fichier complet, \(position) octets servis")
                break
            } else {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }

    private func readRequest(_ fd: Int32) -> String? {
        var buffer = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < 16 * 1024 {
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<count])
            let text = String(decoding: buffer, as: UTF8.self)
            if text.contains("\r\n\r\n") { return text }
        }
        return String(decoding: buffer, as: UTF8.self)
    }

    @discardableResult
    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        var sent = 0
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while sent < data.count {
                let count = write(fd, base.advanced(by: sent), data.count - sent)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
    }
}

enum LocalHTTPServerError: LocalizedError {
    case socket(String)
    var errorDescription: String? { "Erreur du serveur HTTP local (\(String(describing: self)))." }
}