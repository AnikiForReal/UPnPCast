import Foundation
import Darwin
import os

let upnpLog = Logger(subsystem: "com.walidlahiani.upnpcast", category: "discovery")

enum SSDP {
    // Construit par concaténation : un littéral multiligne perd le dernier saut de ligne.
    static let searchMessage = "M-SEARCH * HTTP/1.1\r\n" +
        "HOST: 239.255.255.250:1900\r\n" +
        "MAN: \"ssdp:discover\"\r\n" +
        "MX: 2\r\n" +
        "ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n" +
        "\r\n"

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

        // Sur une machine à plusieurs interfaces (VPN…), le multicast doit partir du LAN.
        if let primary = lanInterfaces().first {
            var ifaddr = primary
            setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &ifaddr,
                       socklen_t(MemoryLayout<in_addr>.size))
            var local = sockaddr_in()
            local.sin_family = sa_family_t(AF_INET)
            local.sin_port = 0
            local.sin_addr = primary
            _ = withUnsafePointer(to: &local) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(1900).bigEndian
        addr.sin_addr.s_addr = inet_addr("239.255.255.250")

        let payload = [UInt8](searchMessage.utf8)

        func send() {
            let sent = withUnsafePointer(to: &addr) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, payload, payload.count, 0, sa,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if sent < 0 {
                upnpLog.error("M-SEARCH sendto a échoué, errno \(errno)")
            }
        }
        send()

        let deadline = Date().addingTimeInterval(timeout)
        var buffer = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count <= 0 {
                if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                    upnpLog.error("recv errno \(errno)")
                }
                // La session réseau local peut n'être prête qu'après le lancement : on renvoie.
                send()
                continue
            }
            let text = String(decoding: buffer[0..<count], as: UTF8.self)
            upnpLog.debug("paquet reçu : \(text.split(separator: "\r\n").first.map(String.init) ?? "?", privacy: .public)")
            guard let parsed = parseResponse(text), found[parsed.uuid] == nil else { continue }
            found[parsed.uuid] = UPnPDevice(
                uuid: parsed.uuid,
                name: parsed.location.host ?? parsed.uuid,
                ip: parsed.location.host ?? "",
                location: parsed.location)
        }
        upnpLog.notice("SSDP : \(found.count) appareil(s) : \(found.values.map(\.name).joined(separator: ", "), privacy: .public)")
        return Array(found.values)
    }

    private static func lanInterfaces() -> [in_addr] {
        var result: [in_addr] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return result }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0,
                  let addr = ptr.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            result.append(addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                $0.pointee.sin_addr
            })
        }
        return result
    }
}

enum DeviceDescription {
    struct Services {
        var name: String
        var avTransport: (url: URL, type: String)?
        var connectionManager: (url: URL, type: String)?
        var renderingControl: (url: URL, type: String)?
    }

    static func parse(xml: String, location: URL) -> Services? {
        guard let rawName = rxFirst(xml, #"<friendlyName>([^<]*)</friendlyName>"#) else { return nil }
        let name = xmlUnescape(rawName).trimmingCharacters(in: .whitespacesAndNewlines)

        var services = Services(name: name)
        for block in rxAll(xml, #"<service>(.*?)</service>"#) {
            guard let type = rxFirst(block, #"<serviceType>([^<]*)</serviceType>"#),
                  var control = rxFirst(block, #"<controlURL>([^<]*)</controlURL>"#)
            else { continue }
            control = control.trimmingCharacters(in: .whitespacesAndNewlines)
            // Résolu contre l'URL de description : gère les chemins relatifs et absolus.
            guard let url = URL(string: control, relativeTo: location)?.absoluteURL else { continue }
            if type.contains("AVTransport") {
                services.avTransport = (url, type)
            } else if type.contains("ConnectionManager") {
                services.connectionManager = (url, type)
            } else if type.contains("RenderingControl") {
                services.renderingControl = (url, type)
            }
        }
        return services
    }

    static func fetch(_ device: UPnPDevice) async throws -> UPnPDevice {
        var request = URLRequest(url: device.location, timeoutInterval: 5)
        request.httpMethod = "GET"
        let (data, _) = try await URLSession.shared.data(for: request)
        let xml = String(decoding: data, as: UTF8.self)
        guard let parsed = parse(xml: xml, location: device.location) else { return device }
        upnpLog.notice("Description \(device.location.absoluteString, privacy: .public) : \(parsed.name, privacy: .public)")
        var result = device
        result.name = parsed.name
        result.controlURL = parsed.avTransport?.url
        result.serviceType = parsed.avTransport?.type
        result.connectionManagerURL = parsed.connectionManager?.url
        result.connectionManagerType = parsed.connectionManager?.type
        result.renderingControlURL = parsed.renderingControl?.url
        result.renderingControlType = parsed.renderingControl?.type
        if let url = parsed.connectionManager?.url, let type = parsed.connectionManager?.type {
            do {
                let sink = try await ConnectionManager.sink(controlURL: url, serviceType: type)
                result.capabilities = DeviceCapabilities.parse(sink: sink)
                upnpLog.notice("Capacités \(parsed.name, privacy: .public) : \(result.capabilities?.entries.count ?? 0, privacy: .public) formats")
            } catch {
                upnpLog.error("Capacités illisibles : \(error.localizedDescription, privacy: .public)")
            }
        }
        return result
    }
}