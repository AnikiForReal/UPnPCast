import Foundation

enum PlaybackPlan: Equatable {
    case direct(fileURL: URL, mime: String)
    /// `estimatedSize` : la TV exige un Content-Length, même pour un flux.
    case ffmpeg(arguments: [String], mime: String, estimatedSize: Int64)
}

struct PlaybackDecision: Equatable {
    let plan: PlaybackPlan
    /// Explication courte affichée dans l'interface.
    let reason: String
}

struct PlaybackPlanner {
    init() {}

    func plan(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?) -> PlaybackPlan {
        decide(media: media, audio: audio, subtitle: subtitle, capabilities: nil).plan
    }

    func decide(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?,
                capabilities: DeviceCapabilities?, startAt: Double = 0) -> PlaybackDecision {
        if startAt <= 0,
           let direct = directPlan(media: media, audio: audio, subtitle: subtitle,
                                   capabilities: capabilities) {
            return PlaybackDecision(plan: direct, reason: directReason(media: media, audio: audio))
        }
        return PlaybackDecision(
            plan: ffmpegPlan(media: media, audio: audio, subtitle: subtitle,
                             capabilities: capabilities, startAt: startAt),
            reason: transcodeReason(media: media, audio: audio, subtitle: subtitle,
                                    capabilities: capabilities))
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
        // Le filtergraph et l'option sont parsés deux fois : ' : \ demandent deux niveaux.
        path.replacingOccurrences(of: "\\", with: "\\\\\\\\")
            .replacingOccurrences(of: "'", with: "\\\\\\'")
            .replacingOccurrences(of: ":", with: "\\\\:")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: ";", with: "\\;")
    }

    /// Chaîne standard HDR → SDR (PQ/HLG vers BT.709).
    static let tonemapFilter = "zscale=t=linear:npl=100,format=gbrpf32le," +
        "zscale=p=bt709,tonemap=tonemap=hable:desat=0," +
        "zscale=t=bt709:m=bt709:r=tv,format=yuv420p"

    private func videoSupported(_ media: MediaFile, capabilities: DeviceCapabilities?) -> Bool {
        if let capabilities {
            return capabilities.supportsVideo(codec: media.videoCodec, height: media.height)
        }
        return media.videoCodec == "h264"
    }

    private func directPlan(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?,
                            capabilities: DeviceCapabilities?) -> PlaybackPlan? {
        guard subtitle == nil,
              !media.isHDR,
              let audio,
              let firstAudio = media.audioTracks.first,
              audio.id == firstAudio.id
        else { return nil }

        let ext = media.url.pathExtension.lowercased()
        let mime = Self.mime(forExtension: ext)
        guard mime != "application/octet-stream" else { return nil }

        if let capabilities {
            guard capabilities.supports(mime: mime, video: media.videoCodec,
                                        audio: audio.codec, height: media.height)
            else { return nil }
            return .direct(fileURL: media.url, mime: mime)
        }
        // Sans capacités annoncées : règles conservatrices validées sur la TV de test.
        switch ext {
        case "mkv":
            guard media.videoCodec == "h264",
                  ["ac3", "aac", "mp3"].contains(audio.codec)
            else { return nil }
        case "mp4", "m4v":
            guard media.videoCodec == "h264",
                  ["aac", "ac3", "mp3"].contains(audio.codec)
            else { return nil }
        default:
            return nil
        }
        return .direct(fileURL: media.url, mime: mime)
    }

    private func ffmpegPlan(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?,
                            capabilities: DeviceCapabilities?, startAt: Double) -> PlaybackPlan {
        var args = ["-hide_banner", "-loglevel", "warning"]
        // Reprise en cours de lecture : -ss avant -i saute vite mais remet les
        // horodatages à 0. Les sous-titres texte, lus par le filtre `subtitles` avec
        // leurs temps absolus, sont resynchronisés par un double setpts.
        if startAt > 0 { args += ["-ss", "\(startAt)"] }
        args += ["-i", media.url.path]
        // Copier un codec que la TV ne lit pas donnerait un écran noir.
        let reencode = subtitle != nil || media.isHDR || !videoSupported(media, capabilities: capabilities)
        let scale = reencode && media.height > 1080
        let shift = startAt > 0

        if let subtitle {
            if let external = subtitle.externalURL {
                // Déjà converti en ASS UTF-8 par ExternalSubtitle.normalize.
                var filters: [String] = []
                if shift { filters.append("setpts=PTS+\(startAt)/TB") }
                if media.isHDR { filters.append(Self.tonemapFilter) }
                if scale { filters.append("scale=-2:1080") }
                filters.append("subtitles=\(Self.escapeFilterPath(external.path))")
                if shift { filters.append("setpts=PTS-\(startAt)/TB") }
                args += ["-vf", filters.joined(separator: ","), "-map", "0:v:0"]
            } else if subtitle.isBitmap {
                var base: [String] = []
                if media.isHDR { base.append(Self.tonemapFilter) }
                if scale { base.append("scale=-2:1080") }
                let graph: String
                if base.isEmpty {
                    graph = "[0:v:0][0:\(subtitle.id)]overlay[v]"
                } else {
                    graph = "[0:v:0]\(base.joined(separator: ","))[base];" +
                        "[0:\(subtitle.id)]scale=-2:1080[sub];[base][sub]overlay[v]"
                }
                args += ["-filter_complex", graph, "-map", "[v]"]
            } else {
                var filters: [String] = []
                if shift { filters.append("setpts=PTS+\(startAt)/TB") }
                if media.isHDR { filters.append(Self.tonemapFilter) }
                if scale { filters.append("scale=-2:1080") }
                // si= attend l'index parmi les sous-titres, pas l'index global du flux.
                let ordinal = media.subtitleTracks.firstIndex { $0.id == subtitle.id } ?? 0
                filters.append("subtitles=\(Self.escapeFilterPath(media.url.path)):si=\(ordinal)")
                if shift { filters.append("setpts=PTS-\(startAt)/TB") }
                args += ["-vf", filters.joined(separator: ","), "-map", "0:v:0"]
            }
        } else {
            var filters: [String] = []
            if media.isHDR { filters.append(Self.tonemapFilter) }
            if scale { filters.append("scale=-2:1080") }
            if !filters.isEmpty { args += ["-vf", filters.joined(separator: ",")] }
            args += ["-map", "0:v:0"]
        }

        args += reencode
            ? ["-c:v", "libx264", "-preset", "veryfast",
               "-b:v", "6M", "-maxrate", "8M", "-bufsize", "16M"]
            : ["-c:v", "copy"]

        if let audio {
            args += ["-map", "0:\(audio.id)", "-c:a", "aac", "-b:a", "256k"]
        } else {
            args += ["-an"]
        }

        // MP4 fragmenté : seul conteneur que cette génération de TV accepte en flux,
        // et le seul qui reste lisible quand on ne connaît pas la taille finale.
        args += ["-movflags", "+frag_keyframe+empty_moov+default_base_moof"]
        // Après un saut en copie de flux, la première image peut être avant la cible.
        if startAt > 0 { args += ["-avoid_negative_ts", "make_zero"] }
        args += ["-f", "mp4", "pipe:1"]
        // La TV refuse un flux sans Content-Length : on annonce une borne haute.
        let remaining = max(media.duration - startAt, 1)
        let estimated: Int64
        if reencode {
            // 6 Mb/s vidéo + 256 kb/s audio, avec une marge : la TV exige une borne haute.
            estimated = Int64(remaining * 0.85 * 1_048_576) + 1_048_576
        } else {
            let fraction = min(1, remaining / max(media.duration, 1))
            estimated = Int64(Double(media.size) * fraction * 1.02) + 1_048_576
        }
        return .ffmpeg(arguments: args, mime: "video/mp4", estimatedSize: estimated)
    }

    private func directReason(media: MediaFile, audio: AudioTrack?) -> String {
        let container = media.url.pathExtension.uppercased()
        let audioLabel = audio.map { " + \($0.codec.uppercased())" } ?? ""
        return "Lecture directe — \(container) \(media.videoCodec.uppercased())\(audioLabel), lue telle quelle par la TV."
    }

    private func transcodeReason(media: MediaFile, audio: AudioTrack?, subtitle: SubtitleTrack?,
                                 capabilities: DeviceCapabilities?) -> String {
        var reasons: [String] = []
        if media.isHDR { reasons.append("HDR converti en SDR") }
        if subtitle != nil { reasons.append("sous-titre incrusté") }
        if !videoSupported(media, capabilities: capabilities) {
            reasons.append("\(media.videoCodec.uppercased()) non pris en charge par la TV")
        }
        if let audio, let first = media.audioTracks.first, audio.id != first.id {
            reasons.append("piste audio \(audio.codec.uppercased()) choisie")
        }
        if media.height > 1080 { reasons.append("réduit en 1080p") }
        if reasons.isEmpty { reasons.append("format non lisible en direct") }
        return "Conversion — " + reasons.joined(separator: " · ") + "."
    }
}
