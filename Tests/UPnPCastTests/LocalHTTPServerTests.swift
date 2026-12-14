import XCTest
@testable import UPnPCastCore

final class LocalHTTPServerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeFile(bytes: [UInt8]) throws -> URL {
        let url = tempDir.appendingPathComponent("sample.bin")
        try Data(bytes).write(to: url)
        return url
    }

    private func get(_ url: URL, range: String? = nil) throws -> (Int, [String: String], Data) {
        var request = URLRequest(url: url)
        if let range { request.setValue(range, forHTTPHeaderField: "Range") }
        let sem = DispatchSemaphore(value: 0)
        var result: (Int, [String: String], Data) = (0, [:], Data())
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let http = response as! HTTPURLResponse
            result = (http.statusCode, http.allHeaderFields as? [String: String] ?? [:], data ?? Data())
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 5)
        return result
    }

    func testFullFileAndRange() throws {
        let bytes = (0..<1000).map { UInt8($0 % 256) }
        let server = LocalHTTPServer()
        server.source = .file(try makeFile(bytes: bytes), mime: "video/x-matroska")
        try server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(server.port)/sample"

        let full = try get(URL(string: base)!)
        XCTAssertEqual(full.0, 200)
        XCTAssertEqual(full.2, Data(bytes))

        let part = try get(URL(string: base)!, range: "bytes=100-199")
        XCTAssertEqual(part.0, 206)
        XCTAssertEqual(part.2, Data(bytes[100..<200]))
        XCTAssertEqual(part.1["Content-Range"], "bytes 100-199/1000")

        let tail = try get(URL(string: base)!, range: "bytes=-100")
        XCTAssertEqual(tail.0, 206)
        XCTAssertEqual(tail.2, Data(bytes[900..<1000]))
        XCTAssertEqual(tail.1["Content-Range"], "bytes 900-999/1000")

        let invalid = try get(URL(string: base)!, range: "bytes=5000-6000")
        XCTAssertEqual(invalid.0, 416)
        XCTAssertEqual(invalid.1["Content-Range"], "bytes */1000")
    }

    func testStreamSource() throws {
        let bytes = (0..<4096).map { UInt8($0 % 256) }
        let url = try makeFile(bytes: bytes)
        let handle = try FileHandle(forReadingFrom: url)
        let server = LocalHTTPServer()
        server.source = .stream(handle, mime: "video/MP2T")
        try server.start()
        defer { server.stop(); try? handle.close() }

        let response = try get(URL(string: "http://127.0.0.1:\(server.port)/stream")!)
        XCTAssertEqual(response.0, 200)
        XCTAssertEqual(response.2, Data(bytes))
    }

    func testSecondStreamClientGets503() throws {
        let bytes = [UInt8](repeating: 9, count: 8_000_000)
        let url = try makeFile(bytes: bytes)
        let handle = try FileHandle(forReadingFrom: url)
        let server = LocalHTTPServer()
        server.source = .stream(handle, mime: "video/MP2T")
        try server.start()
        defer { server.stop(); try? handle.close() }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = server.port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        let request = "GET /stream HTTP/1.1\r\n\r\n"
        _ = request.withCString { write(fd, $0, strlen($0)) }
        Thread.sleep(forTimeInterval: 0.3)   // laisse le serveur bloquer sur l'écriture

        let second = try get(URL(string: "http://127.0.0.1:\(server.port)/stream")!)
        XCTAssertEqual(second.0, 503)
        close(fd)
    }

    func testServerSurvivesClientDisconnect() throws {        let bytes = [UInt8](repeating: 7, count: 2_000_000)
        let server = LocalHTTPServer()
        server.source = .file(try makeFile(bytes: bytes), mime: "video/x-matroska")
        try server.start()
        defer { server.stop() }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = server.port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        let request = "GET /sample HTTP/1.1\r\nRange: bytes=0-1999999\r\n\r\n"
        _ = request.withCString { write(fd, $0, strlen($0)) }
        close(fd)

        let response = try get(URL(string: "http://127.0.0.1:\(server.port)/sample")!)
        XCTAssertEqual(response.0, 200)
        XCTAssertEqual(response.2.count, bytes.count)
    }

    func testClientConnectionCallback() throws {
        let server = LocalHTTPServer()
        server.source = .file(try makeFile(bytes: [1, 2, 3]), mime: "video/mp4")
        let connected = expectation(description: "client connecté")
        server.onClientConnected = { connected.fulfill() }
        try server.start()
        defer { server.stop() }

        _ = try get(URL(string: "http://127.0.0.1:\(server.port)/x")!)
        wait(for: [connected], timeout: 2)
    }
}