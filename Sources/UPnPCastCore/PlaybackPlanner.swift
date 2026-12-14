import Foundation

enum PlaybackPlan: Equatable {
    case direct(fileURL: URL, mime: String)
    case ffmpeg(arguments: [String], mime: String)
}

struct PlaybackPlanner {
    init() {}

    func plan(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?) -> PlaybackPlan {
        if let direct = directPlan(media: media, audio: audio, subtitle: subtitle) {
            return direct
        }
        return ffmpegPlan(media: media, audio: audio, subtitle: subtitle)
    }

    static func mime(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "mkv": return "video/x-matroska"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mpg", "mpeg": return "video/mpeg"
        case "ts", "m2ts": return "video/MP2T"
        case "avi": return "video/x-msvideo"
        case "wmv": return "video/x-ms-wmv"
        default: return "application/octet-stream"
        }
    }

    static func escapeFilterPath(_ path: String) -> String {
        path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: ":", with: "\\:")
    }

    private func directPlan(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?) -> PlaybackPlan? {
        guard subtitle == nil,
              let audio,
              let firstAudio = media.audioTracks.first,
              audio.id == firstAudio.id
        else { return nil }

        let ext = media.url.pathExtension.lowercased()
        switch ext {
        case "mkv":
            guard media.videoCodec == "h264",
                  ["ac3", "aac", "mp3"].contains(audio.codec)
            else { return nil }
            return .direct(fileURL: media.url, mime: "video/x-matroska")
        case "mp4", "m4v":
            guard media.videoCodec == "h264",
                  ["aac", "ac3", "mp3"].contains(audio.codec)
            else { return nil }
            return .direct(fileURL: media.url, mime: "video/mp4")
        default:
            return nil
        }
    }

    private func ffmpegPlan(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?) -> PlaybackPlan {
        var args = ["-hide_banner", "-loglevel", "warning", "-i", media.url.path]
        let reencode = subtitle != nil
        let scale = reencode && media.height > 1080

        if let subtitle {
            if subtitle.isBitmap {
                let base = scale ? "[0:v:0]scale=-2:1080[base];[base]" : "[0:v:0]"
                args += ["-filter_complex", "\(base)[0:\(subtitle.id)]overlay[v]", "-map", "[v]"]
            } else {
                var filters: [String] = []
                if scale { filters.append("scale=-2:1080") }
                // si= attend l'index parmi les sous-titres, pas l'index global du flux.
                let ordinal = media.subtitleTracks.firstIndex { $0.id == subtitle.id } ?? 0
                filters.append("subtitles=\(Self.escapeFilterPath(media.url.path)):si=\(ordinal)")
                args += ["-vf", filters.joined(separator: ","), "-map", "0:v:0"]
            }
        } else {
            args += ["-map", "0:v:0"]
        }

        args += reencode
            ? ["-c:v", "libx264", "-preset", "veryfast"]
            : ["-c:v", "copy"]

        if let audio {
            args += ["-map", "0:\(audio.id)", "-c:a", "aac", "-b:a", "256k"]
        } else {
            args += ["-an"]
        }

        args += ["-f", "mpegts", "pipe:1"]
        return .ffmpeg(arguments: args, mime: "video/MP2T")
    }
}