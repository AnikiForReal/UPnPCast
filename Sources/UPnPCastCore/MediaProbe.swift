import Foundation

struct AudioTrack: Equatable, Identifiable {
    let id: Int
    let codec: String
    let channels: Int
    let language: String
    let title: String

    var displayName: String {
        let base = !title.isEmpty ? title : (!language.isEmpty ? language : "Piste \(id)")
        return "\(base) — \(codec.uppercased()) \(channelLabel)"
    }

    private var channelLabel: String {
        switch channels {
        case 1: return "mono"
        case 2: return "stéréo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels) canaux"
        }
    }
}

struct SubtitleTrack: Equatable, Identifiable {
    private static let textCodecs: Set<String> = [
        "subrip", "srt", "ass", "ssa", "mov_text", "webvtt", "text",
    ]
    private static let bitmapCodecs: Set<String> = [
        "hdmv_pgs_subtitle", "dvd_subtitle",
    ]

    let id: Int
    let codec: String
    let language: String
    let title: String
    /// Renseigné pour un sous-titre externe, déjà converti en ASS UTF-8.
    var externalURL: URL? = nil

    var isBitmap: Bool { Self.bitmapCodecs.contains(codec) }
    var isSupported: Bool { Self.textCodecs.contains(codec) || isBitmap }
    var isExternal: Bool { externalURL != nil }

    var displayName: String {
        let base = !title.isEmpty ? title : (!language.isEmpty ? language : "Piste \(id)")
        let kind = isExternal ? "externe" : codec.uppercased()
        return "\(base) — \(kind)" + (isSupported ? "" : " (non supporté)")
    }
}

struct MediaFile: Equatable {
    let url: URL
    let duration: Double
    let size: Int64
    let videoCodec: String
    let width: Int
    let height: Int
    let audioTracks: [AudioTrack]
    let subtitleTracks: [SubtitleTrack]
    /// HDR (PQ ou HLG) : la TV SDR afficherait des couleurs délavées.
    var isHDR: Bool = false
}

enum MediaProbeError: LocalizedError, Equatable {
    case ffprobeFailed(String)
    case invalidJSON
    case noVideoStream

    var errorDescription: String? {
        switch self {
        case .ffprobeFailed(let message): return "ffprobe a échoué : \(message)"
        case .invalidJSON: return "Réponse ffprobe illisible."
        case .noVideoStream: return "Aucune piste vidéo dans ce fichier."
        }
    }
}

struct FFmpegTools {
    let ffmpeg: URL
    let ffprobe: URL
    let supportsTextSubtitles: Bool

    static let searchPaths = [
        "/opt/homebrew/opt/ffmpeg-full/bin",
        "/usr/local/opt/ffmpeg-full/bin",
        "/opt/homebrew/bin",
        "/opt/anaconda3/bin",
        "/usr/local/bin",
        "/opt/local/bin",
        "/usr/bin",
    ]

    static func detect(searchPaths: [String]) -> FFmpegTools? {
        var fallback: FFmpegTools?
        for directory in searchPaths {
            let ffmpeg = URL(fileURLWithPath: directory).appendingPathComponent("ffmpeg")
            let ffprobe = URL(fileURLWithPath: directory).appendingPathComponent("ffprobe")
            guard FileManager.default.isExecutableFile(atPath: ffmpeg.path),
                  FileManager.default.isExecutableFile(atPath: ffprobe.path)
            else { continue }
            let tools = FFmpegTools(
                ffmpeg: ffmpeg,
                ffprobe: ffprobe,
                supportsTextSubtitles: hasSubtitlesFilter(ffmpeg: ffmpeg))
            if tools.supportsTextSubtitles { return tools }
            if fallback == nil { fallback = tools }
        }
        return fallback
    }

    static func hasSubtitlesFilter(ffmpeg: URL) -> Bool {
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = ["-hide_banner", "-filters"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        return output.split(separator: "\n").contains { $0.contains(" subtitles ") }
    }
}

struct MediaProbe {
    let ffprobe: URL

    func probe(url: URL) throws -> MediaFile {
        let process = Process()
        process.executableURL = ffprobe
        process.arguments = [
            "-v", "error", "-print_format", "json",
            "-show_format", "-show_streams", url.path,
        ]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        do { try process.run() } catch {
            throw MediaProbeError.ffprobeFailed(error.localizedDescription)
        }
        // stderr drainé en parallèle : sinon un gros message bloque le process.
        let group = DispatchGroup()
        var errorData = Data()
        group.enter()
        DispatchQueue.global().async {
            errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw MediaProbeError.ffprobeFailed(
                String(decoding: errorData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try Self.parse(json: data, url: url)
    }

    static func parse(json: Data, url: URL) throws -> MediaFile {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let streams = root["streams"] as? [[String: Any]]
        else { throw MediaProbeError.invalidJSON }
        guard let video = streams.first(where: { $0["codec_type"] as? String == "video" })
        else { throw MediaProbeError.noVideoStream }

        let format = root["format"] as? [String: Any] ?? [:]
        let duration = Double(format["duration"] as? String ?? "") ?? 0
        let size = Int64(format["size"] as? String ?? "") ?? 0

        let audio = streams.compactMap { stream -> AudioTrack? in
            guard stream["codec_type"] as? String == "audio" else { return nil }
            let tags = stream["tags"] as? [String: Any] ?? [:]
            return AudioTrack(
                id: stream["index"] as? Int ?? 0,
                codec: stream["codec_name"] as? String ?? "",
                channels: stream["channels"] as? Int ?? 0,
                language: tags["language"] as? String ?? "",
                title: tags["title"] as? String ?? "")
        }
        let subtitles = streams.compactMap { stream -> SubtitleTrack? in
            guard stream["codec_type"] as? String == "subtitle" else { return nil }
            let tags = stream["tags"] as? [String: Any] ?? [:]
            return SubtitleTrack(
                id: stream["index"] as? Int ?? 0,
                codec: stream["codec_name"] as? String ?? "",
                language: tags["language"] as? String ?? "",
                title: tags["title"] as? String ?? "")
        }

        return MediaFile(
            url: url,
            duration: duration,
            size: size,
            videoCodec: video["codec_name"] as? String ?? "",
            width: video["width"] as? Int ?? 0,
            height: video["height"] as? Int ?? 0,
            audioTracks: audio,
            subtitleTracks: subtitles,
            isHDR: ["smpte2084", "arib-std-b67"].contains(video["color_transfer"] as? String ?? ""))
    }
}