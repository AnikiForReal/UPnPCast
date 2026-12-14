import Foundation

enum UPnPError: LocalizedError {
    case noControlURL
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .noControlURL: return "Ce téléviseur n'expose pas de contrôle AVTransport."
        case .http(let code): return "Le téléviseur a répondu HTTP \(code)."
        }
    }
}

struct AVTransport {
    let device: UPnPDevice

    static func envelope(action: String, serviceType: String, body: String) -> String {
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
        "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
        "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
        "<s:Body><u:\(action) xmlns:u=\"\(serviceType)\"><InstanceID>0</InstanceID>" +
        "\(body)</u:\(action)></s:Body></s:Envelope>"
    }

    func setURI(url: String, metadata: String) async throws {
        try await call("SetAVTransportURI",
                       body: "<CurrentURI>\(xmlEscape(url))</CurrentURI>" +
                            "<CurrentURIMetaData>\(xmlEscape(metadata))</CurrentURIMetaData>")
    }

    func play() async throws {
        try await call("Play", body: "<Speed>1</Speed>")
    }

    func stop() async throws {
        try await call("Stop")
    }

    func transportState() async throws -> String {
        let xml = try await call("GetTransportInfo")
        return rxFirst(xml, #"<CurrentTransportState>([^<]*)</CurrentTransportState>"#) ?? "?"
    }

    @discardableResult
    private func call(_ action: String, body: String = "") async throws -> String {
        guard let controlURL = device.controlURL, let serviceType = device.serviceType else {
            throw UPnPError.noControlURL
        }
        var request = URLRequest(url: controlURL, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(serviceType)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.setValue("UPnPCast/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(Self.envelope(action: action, serviceType: serviceType, body: body).utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 { throw UPnPError.http(status) }
        return String(decoding: data, as: UTF8.self)
    }
}