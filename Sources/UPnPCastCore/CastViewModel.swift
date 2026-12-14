import Foundation
import Darwin

@MainActor
final class CastViewModel: ObservableObject {
    enum Status: Equatable {
        case idle, probing, ready, starting, casting, downloading, converting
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
    @Published private(set) var isPaused = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var volume: Double = 50
    @Published private(set) var notice: String?
    @Published private(set) var conversionProgress: Double = 0
    /// Conversion en cours pendant la lecture (pas de fichier complet à servir).
    @Published private(set) var isTranscoding = false
    /// Avance/retour possible : lecture directe ou fichier déjà converti.
    @Published private(set) var isSeekable = false
    /// Convertir dans un fichier avant lecture : seule façon d'avancer/reculer ensuite.
    @Published var prepareForSeek = false

    private var tools: FFmpegTools?
    private let server = LocalHTTPServer()
    private var ffmpeg: FFmpegProcess?
    private var transport: AVTransport?
    private var renderingControl: RenderingControl?
    private var pollTask: Task<Void, Never>?
    private var commandTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var volumeTask: Task<Void, Never>?
    private var lastFFmpegLog = ""
    private var clientConnected = false
    private var convertedFile: URL?
    /// Sous-titre réellement utilisé au lancement (ASS déjà décalé), réutilisé après un saut.
    private var castSubtitle: SubtitleTrack?
    /// Position (secondes) où commence le flux en cours : non nul après un saut.
    private var transcodeOffset: Double = 0
    /// Identifie le ffmpeg courant : ignore l'onExit d'un processus remplacé.
    private var transcodeToken = UUID()
    private var serverStarted = false
    private var streamCount = 0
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

    init() {
        server.onClientConnected = { [weak self] in
            Task { @MainActor in self?.clientConnected = true }
        }
        server.onLog = { line in
            upnpLog.notice("HTTP \(line, privacy: .public)")
        }
    }

    var isCasting: Bool {
        switch status {
        case .starting, .casting, .converting: return true
        default: return false
        }
    }

    var canCast: Bool {
        media != nil && selectedDevice != nil && !isCasting
    }

    var canSeek: Bool {
        status == .casting
    }

    var hasVolumeControl: Bool {
        selectedDevice?.renderingControlURL != nil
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

    var explanation: String {
        guard let media else { return "" }
        return PlaybackPlanner().decide(
            media: media, audio: selectedAudio, subtitle: selectedSubtitle,
            capabilities: selectedDevice?.capabilities).reason
    }

    var needsConversion: Bool {
        guard let media else { return false }
        if case .ffmpeg = PlaybackPlanner().decide(
            media: media, audio: selectedAudio, subtitle: selectedSubtitle,
            capabilities: selectedDevice?.capabilities).plan {
            return true
        }
        return false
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
                    self.selectedAudioID = Self.preferredAudio(in: media)
                    self.selectedSubtitleID = Self.preferredSubtitle(in: media, tools: tools)
                    self.externalSubtitles = []
                    self.externalSources = [:]
                    self.subtitleOffset = 0
                    self.position = 0
                    self.duration = media.duration
                    self.status = .ready
                }
            } catch {
                await MainActor.run {
                    self?.applyFailure(error.localizedDescription, generation: gen)
                }
            }
        }
    }

    private static func preferredAudio(in media: MediaFile) -> Int? {
        if let language = Preferences.audioLanguage,
           let match = media.audioTracks.first(where: { $0.language == language }) {
            return match.id
        }
        return media.audioTracks.first?.id
    }

    private static func preferredSubtitle(in media: MediaFile, tools: FFmpegTools) -> Int? {
        guard let language = Preferences.subtitleLanguage, !language.isEmpty else { return nil }
        return media.subtitleTracks.first {
            $0.language == language && $0.isSupported
                && ($0.isBitmap || tools.supportsTextSubtitles)
        }?.id
    }

    func selectDevice(id: String?) {
        selectedDeviceID = id
        if let id { Preferences.deviceUUID = id }
    }

    func selectAudio(id: Int?) {
        selectedAudioID = id
        if let language = selectedAudio?.language, !language.isEmpty {
            Preferences.audioLanguage = language
        }
    }

    func selectSubtitle(id: Int?) {
        guard let id else {
            selectedSubtitleID = nil
            Preferences.subtitleLanguage = ""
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
        Preferences.subtitleLanguage = track.language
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
                if let saved = Preferences.deviceUUID,
                   sorted.contains(where: { $0.uuid == saved }) {
                    self.selectedDeviceID = saved
                } else if !sorted.contains(where: { $0.uuid == self.selectedDeviceID }) {
                    self.selectedDeviceID = sorted.first?.uuid
                }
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

        let decision = PlaybackPlanner().decide(
            media: media, audio: selectedAudio, subtitle: subtitle,
            capabilities: device.capabilities)
        castSubtitle = subtitle
        status = .starting
        generation += 1
        let gen = generation
        clientConnected = false
        lastFFmpegLog = ""
        conversionProgress = 0
        isTranscoding = false
        isSeekable = false
        transcodeOffset = 0
        notice = nil
        isPaused = false
        position = 0
        duration = media.duration
        renderingControl = device.renderingControlURL != nil ? RenderingControl(device: device) : nil
        let resume = Preferences.resumePosition(for: media)

        do {
            switch decision.plan {
            case .direct(let url, let directMime):
                server.source = .file(url, mime: directMime)
                try startServerAndPlay(device: device, media: media, mime: directMime,
                                       size: media.size, gen: gen, resume: resume, seekable: true,
                                       audioCodec: selectedAudio?.codec)
            case .ffmpeg(let arguments, let streamMime, let estimatedSize):
                let servedAudio = selectedAudio != nil ? "aac" : nil
                if prepareForSeek {
                    convert(arguments: arguments, mime: streamMime, media: media,
                            device: device, gen: gen, resume: resume, audioCodec: servedAudio)
                } else {
                    // Reprise : le flux démarre directement à la position mémorisée.
                    var args = arguments
                    var mime = streamMime
                    var size = estimatedSize
                    if resume > 30 {
                        let live = PlaybackPlanner().decide(
                            media: media, audio: selectedAudio, subtitle: subtitle,
                            capabilities: device.capabilities, startAt: resume)
                        if case .ffmpeg(let a, let m, let s) = live.plan {
                            args = a
                            mime = m
                            size = s
                            transcodeOffset = resume
                            position = resume
                        }
                    }
                    try startStreamingTranscode(arguments: args, mime: mime,
                                                estimatedSize: size, media: media,
                                                device: device, gen: gen)
                }
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// Conversion à la volée : ffmpeg écrit un MP4 fragmenté servi au fur et à mesure.
    private func startStreamingTranscode(arguments: [String], mime: String, estimatedSize: Int64,
                                         media: MediaFile, device: UPnPDevice, gen: Int,
                                         restart: Bool = false) throws {
        guard let tools else { return }
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPnPCast-\(UUID().uuidString).mp4")
        convertedFile = output
        var args = arguments
        if let index = args.lastIndex(of: "pipe:1") { args[index] = output.path }
        args.insert(contentsOf: ["-progress", "pipe:2", "-nostats"], at: 0)
        let total = max(media.duration - transcodeOffset, 1)
        let token = UUID()
        transcodeToken = token
        let process = FFmpegProcess()
        process.onLog = { [weak self] text in
            if let micros = Self.progressMicros(text) {
                let progress = min(1, micros / 1_000_000 / total)
                Task { @MainActor in self?.conversionProgress = progress }
                return
            }
            let line = text.split(separator: "\n").last.map(String.init) ?? ""
            guard !line.isEmpty else { return }
            upnpLog.notice("ffmpeg dit : \(line, privacy: .public)")
            Task { @MainActor in self?.lastFFmpegLog = line }
        }
        process.onExit = { [weak self] code in
            Task { @MainActor in
                guard let self, self.generation == gen, self.transcodeToken == token else { return }
                self.isTranscoding = false
                if code != 0 {
                    let detail = self.lastFFmpegLog.isEmpty ? "" : " — \(self.lastFFmpegLog)"
                    self.fail("ffmpeg s'est arrêté (code \(code))\(detail).")
                } else {
                    self.conversionProgress = 1
                }
                // Succès : le serveur finit de servir le fichier, la TV s'arrête seule.
            }
        }
        _ = try process.start(executable: tools.ffmpeg, arguments: args)
        ffmpeg = process
        isTranscoding = true
        upnpLog.notice("ffmpeg : \(args.joined(separator: " "), privacy: .public)")
        server.source = .growingFile(output, mime: mime, expectedSize: estimatedSize,
                                     isComplete: { !process.isRunning })
        try startServerAndPlay(device: device, media: media, mime: mime,
                               size: estimatedSize, gen: gen, resume: 0, seekable: false,
                               audioCodec: selectedAudio != nil ? "aac" : nil,
                               restart: restart)
    }

    /// Saut pendant une conversion à la volée : relance ffmpeg à la position demandée
    /// et recaste le flux. Le flux repart de 0, `transcodeOffset` rétablit l'heure réelle.
    private func restartTranscode(at target: Double) {
        guard let media, let device = selectedDevice else { return }
        // Un flux vide (cible = fin) ferait échouer la TV.
        let target = min(target, max(media.duration - 1, 0))
        let decision = PlaybackPlanner().decide(
            media: media, audio: selectedAudio, subtitle: castSubtitle,
            capabilities: device.capabilities, startAt: target)
        guard case .ffmpeg(let arguments, let mime, let estimatedSize) = decision.plan else { return }
        ffmpeg?.stop()
        ffmpeg = nil
        pollTask?.cancel()
        pollTask = nil
        // Nouvelle génération : l'ancienne boucle de suivi ne doit pas arrêter le nouveau flux.
        generation += 1
        let gen = generation
        removeConvertedFile()
        transcodeOffset = target
        position = target
        lastFFmpegLog = ""
        conversionProgress = 0
        notice = nil
        isPaused = false
        clientConnected = false
        do {
            try startStreamingTranscode(arguments: arguments, mime: mime,
                                        estimatedSize: estimatedSize, media: media,
                                        device: device, gen: gen, restart: true)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func startServerAndPlay(device: UPnPDevice, media: MediaFile, mime: String,
                                    size: Int64?, gen: Int, resume: Double,
                                    seekable: Bool, audioCodec: String?,
                                    restart: Bool = false) throws {
        isSeekable = seekable
        if !serverStarted {
            try server.start()
            serverStarted = true
        }
        guard let ip = Self.localIP(towards: device.ip) else {
            throw CastError.noLocalIP
        }
        let ext = mime == "video/x-matroska" ? "mkv" : (mime == "video/mp4" ? "mp4" : "ts")
        // Chemin unique : la TV ne doit pas réutiliser le flux précédent après un saut.
        streamCount += 1
        let url = "http://\(ip):\(server.port)/stream-\(streamCount).\(ext)"
        upnpLog.notice("Cast \(url, privacy: .public) (\(mime, privacy: .public))")
        let transport = AVTransport(device: device)
        self.transport = transport
        let metadata = DIDL.metadata(
            title: media.url.deletingPathExtension().lastPathComponent,
            url: url,
            mime: mime,
            size: size,
            duration: AVTransport.timeString(max(media.duration - transcodeOffset, 1)),
            audioCodec: audioCodec)
        let renderingControl = self.renderingControl
        startWatchdog(generation: gen)

        enqueueTransport {
            do {
                if restart {
                    // La TV Philips refuse SetAVTransportURI en cours de lecture (HTTP 500) :
                    // on l'arrête et on attend qu'elle ait fini sa transition.
                    try? await transport.stop()
                    for _ in 0..<10 {
                        let state = (try? await transport.transportState()) ?? ""
                        if state == "STOPPED" || state == "NO_MEDIA_PRESENT" { break }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
                do {
                    try await transport.setURI(url: url, metadata: metadata)
                } catch {
                    guard restart else { throw error }
                    // Transition encore en cours : une seconde tentative après une pause.
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    try await transport.setURI(url: url, metadata: metadata)
                }
                try await transport.play()
                if seekable, resume > 30 {
                    // Laisse à la TV le temps de démarrer avant de la déplacer.
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    do {
                        try await transport.seek(to: resume)
                    } catch {
                        // Certaines TV refusent un Seek trop tôt après le Play.
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        try? await transport.seek(to: resume)
                    }
                }
                let volume = try? await renderingControl?.volume()
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.status = .casting
                    if let volume { self.volume = Double(volume) }
                    self.startPolling(transport: transport, generation: gen)
                }
            } catch {
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.fail(error.localizedDescription)
                }
            }
        }
    }

    /// Conversion complète dans un fichier temporaire : la TV peut ensuite avancer/reculer.
    private func convert(arguments: [String], mime: String, media: MediaFile,
                         device: UPnPDevice, gen: Int, resume: Double, audioCodec: String?) {
        guard let tools else { return }
        status = .converting
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPnPCast-\(UUID().uuidString).mp4")
        convertedFile = output
        var args = arguments
        if let index = args.lastIndex(of: "pipe:1") { args[index] = output.path }
        // Fichier complet : index au début pour que la TV puisse avancer/reculer.
        if let index = args.firstIndex(of: "-movflags"), index + 1 < args.count {
            args[index + 1] = "+faststart"
        }
        args.insert(contentsOf: ["-progress", "pipe:2", "-nostats"], at: 0)

        let process = FFmpegProcess()
        let total = max(media.duration, 1)
        process.onLog = { [weak self] text in
            if let micros = Self.progressMicros(text) {
                let progress = min(1, micros / 1_000_000 / total)
                Task { @MainActor in self?.conversionProgress = progress }
                return
            }
            let line = text.split(separator: "\n").last.map(String.init) ?? ""
            guard !line.isEmpty else { return }
            Task { @MainActor in self?.lastFFmpegLog = line }
        }
        process.onExit = { [weak self] code in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                guard code == 0, FileManager.default.fileExists(atPath: output.path) else {
                    let detail = self.lastFFmpegLog.isEmpty ? "" : " — \(self.lastFFmpegLog)"
                    self.fail("Conversion impossible (code \(code))\(detail).")
                    return
                }
                self.conversionProgress = 1
                let size = (try? FileManager.default
                    .attributesOfItem(atPath: output.path)[.size] as? Int64) ?? 0
                do {
                    self.server.source = .file(output, mime: mime)
                    try self.startServerAndPlay(device: device, media: media, mime: mime,
                                                size: size, gen: gen, resume: resume,
                                                seekable: true, audioCodec: audioCodec)
                } catch {
                    self.fail(error.localizedDescription)
                }
            }
        }
        do {
            _ = try process.start(executable: tools.ffmpeg, arguments: args)
            ffmpeg = process
        } catch {
            fail(error.localizedDescription)
        }
    }

    func togglePause() {
        guard status == .casting, let transport else { return }
        let pausing = !isPaused
        let gen = generation
        enqueueTransport {
            do {
                if pausing {
                    try await transport.pause()
                } else {
                    try await transport.play()
                }
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.isPaused = pausing
                    self.notice = nil
                }
            } catch {
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.notice = error.localizedDescription
                }
            }
        }
    }

    func skip(by seconds: Double) {
        guard canSeek else { return }
        let target = min(max(position + seconds, 0), duration > 0 ? duration : .infinity)
        if !isSeekable {
            restartTranscode(at: target)
            return
        }
        guard let transport else { return }
        let gen = generation
        // La TV compte depuis le début du flux servi, pas depuis le début du film.
        let relative = target - transcodeOffset
        enqueueTransport {
            do {
                try await transport.seek(to: relative)
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.position = target
                    self.notice = nil
                }
            } catch {
                await MainActor.run {
                    guard self.generation == gen else { return }
                    self.notice = error.localizedDescription
                }
            }
        }
    }

    func setVolume(_ value: Double) {
        volume = value
        volumeTask?.cancel()
        guard let renderingControl else { return }
        let target = Int(value.rounded())
        volumeTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            try? await renderingControl.setVolume(target)
        }
    }

    func stop() {
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        volumeTask?.cancel()
        if let media, position > 0 {
            Preferences.setResumePosition(position, for: media)
        }
        if let transport {
            enqueueTransport { try? await transport.stop() }
        }
        transport = nil
        server.stop()
        serverStarted = false
        server.source = nil
        ffmpeg?.stop()
        ffmpeg = nil
        transcodeToken = UUID()
        removeConvertedFile()
        isPaused = false
        position = 0
        conversionProgress = 0
        isTranscoding = false
        isSeekable = false
        transcodeOffset = 0
        castSubtitle = nil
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
        upnpLog.error("Échec : \(message, privacy: .public)")
        generation += 1
        pollTask?.cancel()
        pollTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        volumeTask?.cancel()
        if let media, position > 0 {
            Preferences.setResumePosition(position, for: media)
        }
        if let transport {
            enqueueTransport { try? await transport.stop() }
        }
        transport = nil
        server.stop()
        serverStarted = false
        server.source = nil
        ffmpeg?.stop()
        ffmpeg = nil
        transcodeToken = UUID()
        removeConvertedFile()
        isPaused = false
        isTranscoding = false
        isSeekable = false
        transcodeOffset = 0
        castSubtitle = nil
        status = .failed(message)
    }

    private func removeConvertedFile() {
        if let convertedFile {
            try? FileManager.default.removeItem(at: convertedFile)
        }
        convertedFile = nil
    }

    /// La TV doit demander le flux rapidement, sinon c'est qu'elle a ignoré le cast.
    private func startWatchdog(generation gen: Int) {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard let self, self.generation == gen, !self.clientConnected else { return }
            self.fail("La TV n'a pas demandé le flux. Vérifie qu'elle est allumée et sur le même réseau.")
        }
    }

    private func startPolling(transport: AVTransport, generation gen: Int) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var sawPlaying = false
            var stoppedCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, self.generation == gen else { return }
                let state = (try? await transport.transportState()) ?? "?"
                if state == "PLAYING" {
                    sawPlaying = true
                    stoppedCount = 0
                    self.isPaused = false
                } else if state == "PAUSED_PLAYBACK" {
                    self.isPaused = true
                }
                if sawPlaying && (state == "STOPPED" || state == "NO_MEDIA_PRESENT") {
                    self.stop()
                    return
                }
                // La TV a reçu l'URI mais n'a jamais démarré : format refusé.
                if !sawPlaying && (state == "STOPPED" || state == "NO_MEDIA_PRESENT") {
                    stoppedCount += 1
                    if stoppedCount >= 3 {
                        self.fail("La TV n'a pas démarré la lecture (format refusé ?).")
                        return
                    }
                } else {
                    stoppedCount = 0
                }
                if let info = try? await transport.position() {
                    self.position = self.transcodeOffset + info.elapsed
                    if info.duration > 0 {
                        self.duration = self.transcodeOffset + info.duration
                    }
                    if let media = self.media {
                        Preferences.setResumePosition(self.position, for: media)
                    }
                }
            }
        }
    }

    static func progressMicros(_ text: String) -> Double? {
        guard let range = text.range(of: #"out_time_us=\d+"#, options: .regularExpression)
        else { return nil }
        return Double(text[range].dropFirst("out_time_us=".count))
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
}

enum CastError: LocalizedError {
    case noLocalIP
    var errorDescription: String? {
        "Impossible de trouver l'adresse réseau locale pour joindre la TV."
    }
}
