import Foundation

/// Ce que la TV annonce savoir lire (ConnectionManager/GetProtocolInfo).
struct DeviceCapabilities: Hashable {
    struct Entry: Hashable {
        let mime: String
        let profile: String?
    }

    let entries: [Entry]

    static func parse(sink: String) -> DeviceCapabilities {
        let entries = sink.split(separator: ",").compactMap { raw -> Entry? in
            let fields = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { return nil }
            let mime = fields[2].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !mime.isEmpty else { return nil }
            let profile = fields.dropFirst(3).joined(separator: ":")
                .split(separator: ";")
                .first { $0.hasPrefix("DLNA.ORG_PN=") }
                .map { String($0.dropFirst("DLNA.ORG_PN=".count)) }
            return Entry(mime: mime, profile: profile)
        }
        return DeviceCapabilities(entries: entries)
    }

    /// Le profil DLNA encode codec vidéo, codec audio et définition.
    func supports(mime: String, video: String, audio: String?, height: Int) -> Bool {
        let candidates = entries.filter { $0.mime == mime }
        guard !candidates.isEmpty else { return false }
        let videoTokens = Self.videoTokens[video] ?? []
        let audioTokens = Self.audioTokens[audio ?? ""] ?? []
        let matched = candidates.compactMap(\.profile).contains { profile in
            guard videoTokens.contains(where: profile.contains) else { return false }
            if !audioTokens.isEmpty, !audioTokens.contains(where: profile.contains) { return false }
            return fits(profile: profile, height: height)
        }
        if matched { return true }
        // Entrée « video/mp4:* » : la TV accepte le conteneur sans préciser les codecs,
        // on retombe sur les règles conservatrices.
        if candidates.contains(where: { $0.profile == nil }) {
            return height <= 1080 && video == "h264"
                && ["ac3", "aac", "mp3"].contains(audio ?? "")
        }
        return false
    }

    func supportsVideo(codec: String, height: Int) -> Bool {
        let tokens = Self.videoTokens[codec] ?? []
        guard !tokens.isEmpty else { return false }
        return entries.contains { entry in
            guard let profile = entry.profile,
                  tokens.contains(where: profile.contains)
            else { return false }
            return fits(profile: profile, height: height)
        }
    }

    private func fits(profile: String, height: Int) -> Bool {
        height <= 1080 || ["UHD", "4K", "2160"].contains(where: profile.contains)
    }

    private static let videoTokens: [String: [String]] = [
        "h264": ["AVC_"], "hevc": ["HEVC"], "mpeg2video": ["MPEG_"],
        "mpeg4": ["MPEG4"], "wmv3": ["WMV"], "vc1": ["WMV"],
    ]
    private static let audioTokens: [String: [String]] = [
        "ac3": ["AC3"], "eac3": ["EAC3"], "aac": ["AAC"],
        "mp3": ["MPEG1_L3", "MP3"], "dts": ["DTS"],
    ]
}
