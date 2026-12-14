import Foundation

enum UPnPError: LocalizedError {
    case noControlURL
    case http(action: String, code: Int)
    case fault(String)

    var errorDescription: String? {
        switch self {
        case .noControlURL: return "Ce téléviseur n'expose pas de contrôle AVTransport."
        case .http(let action, let code):
            return "Le téléviseur a refusé \(action) (HTTP \(code))."
        case .fault(let code): return "Le téléviseur a refusé la commande (erreur UPnP \(code))."
        }
    }
}

enum SOAP {
    static func envelope(action: String, serviceType: String, body: String,
                         instanceID: Bool = true) -> String {
        let instance = instanceID ? "<InstanceID>0</InstanceID>" : ""
        return "<?xml version=\"1.0\" encoding=\"utf-8\"?>" +
        "<s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" " +
        "s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">" +
        "<s:Body><u:\(action) xmlns:u=\"\(serviceType)\">\(instance)" +
        "\(body)</u:\(action)></s:Body></s:Envelope>"
    }

    static func call(controlURL: URL, serviceType: String, action: String,
                     body: String = "", instanceID: Bool = true) async throws -> String {
        var request = URLRequest(url: controlURL, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(serviceType)#\(action)\"", forHTTPHeaderField: "SOAPAction")
        request.setValue("UPnPCast/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(envelope(action: action, serviceType: serviceType,
                                         body: body, instanceID: instanceID).utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 { throw UPnPError.http(action: action, code: status) }
        let xml = String(decoding: data, as: UTF8.self)
        // Certaines TV renvoient un fault UPnP avec un statut HTTP 200.
        if xml.contains("<s:Fault") || xml.contains("<UPnPError") {
            let code = rxFirst(xml, #"<errorCode>([^<]*)</errorCode>"#) ?? "?"
            throw UPnPError.fault(code)
        }
        return xml
    }
}

struct AVTransport {
    let device: UPnPDevice

    static func envelope(action: String, serviceType: String, body: String) -> String {
        SOAP.envelope(action: action, serviceType: serviceType, body: body)
    }

    func setURI(url: String, metadata: String) async throws {
        try await call("SetAVTransportURI",
                       body: "<CurrentURI>\(xmlEscape(url))</CurrentURI>" +
                            "<CurrentURIMetaData>\(xmlEscape(metadata))</CurrentURIMetaData>")
    }

    func play() async throws {
        try await call("Play", body: "<Speed>1</Speed>")
    }

    func pause() async throws {
        try await call("Pause")
    }

    func stop() async throws {
        try await call("Stop")
    }

    func seek(to seconds: Double) async throws {
        try await call("Seek", body: "<Unit>REL_TIME</Unit><Target>\(Self.timeString(seconds))</Target>")
    }

    func transportState() async throws -> String {
        let xml = try await call("GetTransportInfo")
        return rxFirst(xml, #"<CurrentTransportState>([^<]*)</CurrentTransportState>"#) ?? "?"
    }

    func position() async throws -> (elapsed: Double, duration: Double) {
        let xml = try await call("GetPositionInfo")
        return (Self.seconds(from: rxFirst(xml, #"<RelTime>([^<]*)</RelTime>"#)),
                Self.seconds(from: rxFirst(xml, #"<TrackDuration>([^<]*)</TrackDuration>"#)))
    }

    static func timeString(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// « 00:07:33 » ou « 0:07:33.250 » ; 0 si la TV répond NOT_IMPLEMENTED.
    static func seconds(from text: String?) -> Double {
        guard let text else { return 0 }
        let parts = text.split(separator: ":")
        guard parts.count == 3,
              let hours = Double(parts[0]),
              let minutes = Double(parts[1]),
              let seconds = Double(parts[2])
        else { return 0 }
        return hours * 3600 + minutes * 60 + seconds
    }

    @discardableResult
    private func call(_ action: String, body: String = "") async throws -> String {
        guard let controlURL = device.controlURL, let serviceType = device.serviceType else {
            throw UPnPError.noControlURL
        }
        return try await SOAP.call(controlURL: controlURL, serviceType: serviceType,
                                   action: action, body: body)
    }
}

struct RenderingControl {
    let device: UPnPDevice

    func volume() async throws -> Int {
        let xml = try await call("GetVolume", body: "<Channel>Master</Channel>")
        return Int(rxFirst(xml, #"<CurrentVolume>([^<]*)</CurrentVolume>"#) ?? "") ?? 0
    }

    func setVolume(_ value: Int) async throws {
        try await call("SetVolume",
                       body: "<Channel>Master</Channel><DesiredVolume>\(min(100, max(0, value)))</DesiredVolume>")
    }

    @discardableResult
    private func call(_ action: String, body: String = "") async throws -> String {
        guard let controlURL = device.renderingControlURL,
              let serviceType = device.renderingControlType
        else { throw UPnPError.noControlURL }
        return try await SOAP.call(controlURL: controlURL, serviceType: serviceType,
                                   action: action, body: body)
    }
}

enum ConnectionManager {
    static func sink(controlURL: URL, serviceType: String) async throws -> String {
        let xml = try await SOAP.call(controlURL: controlURL, serviceType: serviceType,
                                      action: "GetProtocolInfo", instanceID: false)
        return rxFirst(xml, #"<Sink>([^<]*)</Sink>"#) ?? ""
    }
}
