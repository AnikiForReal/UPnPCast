import Foundation
import Darwin

@MainActor
final class CastViewModel: ObservableObject {
    enum Status: Equatable {
        case idle, probing, ready, starting, casting, downloading
        case failed(String)
    }

    @Published private(set) var media: MediaFile?
    @Published private(set) var devices: [UPnPDevice] = []
    @Published var selectedDeviceID: String?
    @Published var selectedAudioID: Int?
    @Published var selectedSubtitleID: Int?
    @Published private(set) var status: Status = .idle
    @Published private(set) var isScanning = false
    @Published private(set) var externalSubtitles: [SubtitleTrack] = []
    @Published var subtitleOffset: Double = 0

    private var tools: FFmpegTools?
    private let server = LocalHTTPServer()
    private var ffmpeg: FFmpegProcess?
    private var transport: AVTransport?
    private var pollTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private var lastFFmpegLog = ""
    // Incrémenté à chaque cast/arrêt : invalide les tâches en vol.
    private var generation = 0
    private var externalSources: [Int: (source: URL, encoding: String)] = [:]
    private var nextExternalID = -1
    private let subtitleDirectory: URL = {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPnPCast-subs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    var isCasting: Bool {
        switch status {
        case .starting, .casting: return true
        default: return false
        }
    }

    var canCast: Bool {
        media != nil && selectedDevice != nil && !isCasting
    }

    var availableSubtitles: [SubtitleTrack] {
        guard let media else { return externalSubtitles }
        let embedded = media.subtitleTracks.filter {
            $0.isSupported && ($0.isBitmap || (tools?.supportsTextSubtitles ?? false))
        }
        return embedded + externalSubtitles
    }

    var selectedSubtitleIsExternal: Bool {
        selectedSubtitle?.isExternal ?? false
    }

    private var selectedDevice: UPnPDevice? {
        devices.first { $0.uuid == selectedDeviceID }
    }

    private var selectedAudio: AudioTrack? {
        media?.audioTracks.first { $0.id == selectedAudioID }
    }

    private var selectedSubtitle: SubtitleTrack? {
        if let id = selectedSubtitleID,
           let external = externalSubtitles.first(where: { $0.id == id }) {
            return external
        }
        return media?.subtitleTracks.first { $0.id == selectedSubtitleID }
    }

    func load(url: URL) {
        stop()
        status = .probing
        generation += 1
        let gen = generation
        Task.detached { [weak self] in
            guard let tools = FFmpegTools.detect(searchPaths: FFmpegTools.searchPaths) else {
                await MainActor.run { self?.applyFailure("ffmpeg introuvable", generation: gen) }
                return
            }
            do {
                let media = try MediaProbe(ffprobe: tools.ffprobe).probe(url: url)
                await MainActor.run {
                    guard let self, self.generation == gen else { return }
                    self.tools = tools
                    self.media = media
                    self.selectedAudioID = media.audioTracks.first?.id
                    self.selectedSubtitleID = nil
                    self.externalSubtitles = []
                    self.externalSources = [:]
                    self.subtitleOffset = 0
                    self.status = .ready
                }
            } catch {
                await MainActor.run {
                    self?.applyFailure(error.localizedDescription, generation: gen)
                }
            }
        }
    }

    func selectSubtitle(id: Int?) {
        guard let id else {
            selectedSubtitleID = nil
            return
        }
        if externalSubtitles.contains(where: { $0.id == id }) {
            selectedSubtitleID = id
            return
        }
        guard let track = media?.subtitleTracks.first(where: { $0.id == id }),
              track.isSupported
        else { return }
        if !track.isBitmap && !(tools?.supportsTextSubtitles ?? false) { return }
        selectedSubtitleID = id
    }

    func addExternalSubtitle(fileURL: URL) {
        guard let tools else {
            fail("ffmpeg introuvable.")
            return
        }
        let ext = fileURL.pathExtension.lowercased()
        guard ExternalSubtitle.supportedExtensions.contains(ext) else {
            fail("Format non supporté : .\(ext) (SRT, ASS ou VTT attendu).")
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            guard data.count <= ExternalSubtitle.maxBytes else {
                throw ExternalSubtitleError.tooLarge
            }
            let encoding = ExternalSubtitle.detectEncoding(data)
            let copy = subtitleDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try data.write(to: copy)
            let ass = try ExternalSubtitle.normalize(
                source: copy, encoding: encoding, offset: 0,
                ffmpeg: tools.ffmpeg, directory: subtitleDirectory)

            let id = nextExternalID
            nextExternalID -= 1
            externalSources[id] = (copy, encoding)
            externalSubtitles.append(SubtitleTrack(
                id: id, codec: "ass", language: "",
                title: fileURL.deletingPathExtension().lastPathComponent,
                externalURL: ass))
            subtitleOffset = 0
            selectedSubtitleID = id
            status = .ready
        } catch {
            fail("Sous-titre : \(error.localizedDescription)")
        }
    }

    func addExternalSubtitle(url: URL) {
        guard tools != nil else {
            fail("ffmpeg introuvable.")
            return
        }
        status = .downloading
        let directory = subtitleDirectory
        Task.detached { [weak self] in
            do {
                let file = try await ExternalSubtitle.download(url, to: directory)
                await MainActor.run { self?.addExternalSubtitle(fileURL: file) }
            } catch {
                await MainActor.run {
                    self?.fail("Téléchargement : \(error.localizedDescription)")
                }
            }
        }
    }

    func refreshDevices() {
        guard !isScanning else { return }
        isScanning = true
        Task.detached { [weak self] in
            // La session réseau local peut démarrer après l'app : on réessaie.
            var found: [UPnPDevice] = []
            for attempt in 0..<3 {
                found = SSDP.discover(timeout: 4)
                if !found.isEmpty { break }
                if attempt < 2 { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            }
            var described: [UPnPDevice] = []
            for device in found {
                if let fetched = try? await DeviceDescription.fetch(device) {
                    described.append(fetched)
                } else {
                    upnpLog.error("Description illisible pour \(device.location.absoluteString)")
                    described.append(device)
                }
            }
            let sorted = described.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            await MainActor.run {
                guard let self else { return }
                self.devices = sorted
                if self.selectedDeviceID == nil { self.selectedDeviceID = sorted.first?.uuid }
                self.isScanning = false
            }
        }
    }

    func cast() {
        guard !isCasting, let media, let device = selectedDevice, let tools else { return }

        // Le décalage est appliqué en régénérant l'ASS : le filtre subtitles n'a pas d'offset.
        var subtitle = selectedSubtitle
        if let external = subtitle, external.isExternal, subtitleOffset != 0,
           let source = externalSources[external.id] {
            do {
                let ass = try ExternalSubtitle.normalize(
                    source: source.source, encoding: source.encoding, offset: subtitleOffset,
                    ffmpeg: tools.ffmpeg, directory: subtitleDirectory)
                subtitle = SubtitleTrack(
                    id: external.id, codec: external.codec, language: external.language,
                    title: external.title, externalURL: ass)
            } catch {
                fail("Sous-titre : \(error.localizedDescription)")
                return
            }
        }

        status = .starting
        generation += 1
        let gen = generation
        lastFFmpegLog = ""
        let plan = PlaybackPlanner().plan(
            media: media, audio: selectedAudio, subtitle: subtitle)
        do {
            let mime: String
            let announcedSize: Int64?
            switch plan {
            case .direct(let url, let directMime):
                server.source = .file(url, mime: directMime)
                mime = directMime
                announcedSize = media.size
            case .ffmpeg(let arguments, let streamMime):
                let process = FFmpegProcess()
                process.onLog = { [weak self] text in
                    let line = text.split(separator: "\n").last.map(String.init) ?? ""
                    guard !line.isEmpty else { return }
                    Task { @MainActor in self?.lastFFmpegLog = line }
                }
                process.onExit = { [weak self] code in
                    Task { @MainActor in
                        guard let self, self.isCasting else { return }
                        if code == 0 {
                            self.stop()   // fin normale du flux
                        } else {
                            let detail = self.lastFFmpegLog.isEmpty ? "" : " — \(self.lastFFmpegLog)"
                            self.fail("ffmpeg s'est arrêté (code \(code))\(detail).")
                        }
                    }
                }
                let handle = try process.start(executable: tools.ffmpeg, arguments: arguments)
                ffmpeg = process
                server.source = .stream(handle, mime: streamMime)
                mime = streamMime
                announcedSize = nil
            }
            try server.start()

            guard let ip = Self.localIP(towards: device.ip) else {
                fail("Impossible de trouver l'adresse réseau locale pour joindre la TV.")
                return
            }
            let ext = mime == "video/x-matroska" ? "mkv" : (mime == "video/mp4" ? "mp4" : "ts")
            let url = "http://\(ip):\(server.port)/stream.\(ext)"
            let transport = AVTransport(device: device)
            self.transport = transport
            let metadata = DIDL.metadata(
                title: media.url.deletingPathExtension().lastPathComponent,
                url: url,
                mime: mime,
                size: announcedSize,
                duration: Self.durationString(media.duration),
                audioCodec: selectedAudio?.codec)

            enqueueTransport {
                do {
                    try await transport.setURI(url: url, metadata: metadata)
                    try await transport.play()
                    await MainActor.run {
                        guard self.generation == gen else { return }
                        self.status = .casting
                        self.startPolling(transport: transport, generation: gen)
                    }
                } catch {
                    await MainActor.run {
                        guard self.generation == gen else { return }
                        self.fail(error.localizedDescription)
                    }
                }
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    func stop() {
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        if let transport {
            enqueueTransport { try? await transport.stop() }
        }
        transport = nil
        server.stop()
        server.source = nil
        ffmpeg?.stop()
        ffmpeg = nil
        status = media != nil ? .ready : .idle
    }

    // Les commandes TV passent par une file sérialisée : un Stop ne peut pas
    // doubler le Play d'un cast suivant.
    private func enqueueTransport(_ operation: @escaping () async -> Void) {
        let previous = commandTask
        commandTask = Task {
            _ = await previous?.result
            await operation()
        }
    }

    private func applyFailure(_ message: String, generation gen: Int) {
        guard generation == gen else { return }
        fail(message)
    }

    private func fail(_ message: String) {
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        if let transport {
            enqueueTransport { try? await transport.stop() }
        }
        transport = nil
        server.stop()
        server.source = nil
        ffmpeg?.stop()
        ffmpeg = nil
        status = .failed(message)
    }

    private func startPolling(transport: AVTransport, generation gen: Int) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var sawPlaying = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, self.generation == gen else { return }
                let state = (try? await transport.transportState()) ?? "?"
                if state == "PLAYING" { sawPlaying = true }
                if sawPlaying && (state == "STOPPED" || state == "NO_MEDIA_PRESENT") {
                    self.stop()
                    return
                }
            }
        }
    }

    private static func localIP(towards host: String) -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(9).bigEndian
        addr.sin_addr.s_addr = inet_addr(host)
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else { return nil }
        let ip = String(cString: inet_ntoa(local.sin_addr))
        return ip == "0.0.0.0" ? nil : ip
    }

    private static func durationString(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}
