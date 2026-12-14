import Foundation

enum DIDL {
    private static let flags = "DLNA.ORG_OP=01;DLNA.ORG_CI=0;" +
        "DLNA.ORG_FLAGS=01700000000000000000000000000000"

    static func protocolInfo(mime: String, audioCodec: String?) -> String {
        switch mime {
        case "video/x-matroska":
            // Le profil annoncé doit correspondre à l'audio réel, sinon certaines TV refusent.
            let profile: String
            switch audioCodec {
            case "ac3": profile = "DLNA.ORG_PN=AVC_MKV_HP_HD_AC3;"
            case "aac": profile = "DLNA.ORG_PN=AVC_MKV_HP_HD_AAC_MULT5;"
            case "mp3": profile = "DLNA.ORG_PN=AVC_MKV_HP_HD_MPEG1_L3;"
            default: profile = ""
            }
            return "http-get:*:video/x-matroska:\(profile)\(flags)"
        case "video/mp4":
            return "http-get:*:video/mp4:\(flags)"
        case "video/MP2T":
            return "http-get:*:video/MP2T:\(flags)"
        default:
            return "http-get:*:\(mime):\(flags)"
        }
    }

    static func metadata(title: String, url: String, mime: String,
                         size: Int64?, duration: String, audioCodec: String?) -> String {
        // Un flux transcode n'a pas de taille connue : on omet l'attribut.
        let sizeAttribute = size.map { " size=\"\($0)\"" } ?? ""
        return "<DIDL-Lite xmlns=\"urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/\" " +
        "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " +
        "xmlns:upnp=\"urn:schemas-upnp-org:metadata-1-0/upnp/\">" +
        "<item id=\"0\" parentID=\"-1\" restricted=\"1\">" +
        "<dc:title>\(xmlEscape(title))</dc:title>" +
        "<upnp:class>object.item.videoItem</upnp:class>" +
        "<res protocolInfo=\"\(protocolInfo(mime: mime, audioCodec: audioCodec))\"\(sizeAttribute) " +
        "duration=\"\(duration)\">\(xmlEscape(url))</res></item></DIDL-Lite>"
    }
}
