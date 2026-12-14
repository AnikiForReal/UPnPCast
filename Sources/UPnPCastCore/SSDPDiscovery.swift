import Foundation
import Darwin

enum SSDP {
    static func parseResponse(_ text: String) -> (uuid: String, location: URL)? {
        guard let locationString = rxFirst(text, #"(?im)^LOCATION:[ \t]*(\S+)"#),
              let url = URL(string: locationString),
              let uuid = rxFirst(text, #"(?im)^USN:[ \t]*uuid:([0-9a-fA-F-]+)"#)
        else { return nil }
        return (uuid.lowercased(), url)
    }

    static func discover(timeout: TimeInterval) -> [UPnPDevice] {
        var found: [String: UPnPDevice] = [:]
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var ttl: Int32 = 4
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(1900).bigEndian
        addr.sin_addr.s_addr = inet_addr("239.255.255.250")

        let search = """
        M-SEARCH * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        MAN: "ssdp:discover"\r
        MX: 2\r
        ST: urn:schemas-upnp-org:device:MediaRenderer:1\r
        \r
        """
        let payload = [UInt8](search.utf8)

        func send() {
            withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    _ = sendto(fd, payload, payload.count, 0, sa,
                               socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        send()

        let deadline = Date().addingTimeInterval(timeout)
        var resent = false
        var buffer = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count <= 0 {
                if !resent {
                    resent = true
                    send()
                }
                continue
            }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            guard let parsed = parseResponse(text), found[parsed.uuid] == nil else { continue }
            found[parsed.uuid] = UPnPDevice(
                uuid: parsed.uuid,
                name: parsed.location.host ?? parsed.uuid,
                ip: parsed.location.host ?? "",
                location: parsed.location)
        }
        return Array(found.values)
    }
}

enum DeviceDescription {
    static func parse(xml: String, location: URL) -> (name: String, controlURL: URL?, serviceType: String?)? {
        guard let rawName = rxFirst(xml, #"<friendlyName>([^<]*)</friendlyName>"#) else { return nil }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = "\(location.scheme ?? "http")://\(location.host ?? "")" +
            (location.port.map { ":\($0)" } ?? "")

        for block in rxAll(xml, #"<service>(.*?)</service>"#) {
            guard let type = rxFirst(block, #"<serviceType>([^<]*)</serviceType>"#),
                  type.contains("AVTransport"),
                  var control = rxFirst(block, #"<controlURL>([^<]*)</controlURL>"#)
            else { continue }
            control = control.trimmingCharacters(in: .whitespacesAndNewlines)
            if !control.lowercased().hasPrefix("http") {
                control = base + (control.hasPrefix("/") ? control : "/" + control)
            }
            return (name, URL(string: control), type)
        }
        return (name, nil, nil)
    }

    static func fetch(_ device: UPnPDevice) async throws -> UPnPDevice {
        let (data, _) = try await URLSession.shared.data(from: device.location)
        let xml = String(decoding: data, as: UTF8.self)
        guard let parsed = parse(xml: xml, location: device.location) else { return device }
        var result = device
        result.name = parsed.name
        result.controlURL = parsed.controlURL
        result.serviceType = parsed.serviceType
        return result
    }
}