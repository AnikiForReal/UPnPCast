import Foundation
import Darwin

@MainActor
final class CastViewModel: ObservableObject {
    enum Status: Equatable {
        case idle, probing, ready, starting, casting
        case failed(String)
    }

    @Published private(set) var media: MediaFile?
    @Published private(set) var devices: [UPnPDevice] = []
    @Published var selectedDeviceID: String?
    @Published var selectedAudioID: Int?
    @Published var selectedSubtitleID: Int?
    @Published private(set) var status: Status = .idle
    @Published private(set) var isScanning = false

    private var tools: FFmpegTools?
    private let server = LocalHTTPServer()
    private var ffmpeg: FFmpegProcess?
    private var transport: AVTransport?
    private var pollTask: Task<Void, Never>?

    var isCasting: Bool {
        switch status {
        case .starting, .casting: return true
        default: return false
        }
    }

    var canCast: Bool {
        media != nil && selectedDevice != nil && !isCasting
    }

    private var selectedDevice: UPnPDevice? {
        devices.first { $0.uuid == selectedDeviceID }
    }

    private var selectedAudio: AudioTrack? {
        media?.audioTracks.first { $0.id == selectedAudioID }
    }

    private var selectedSubtitle: SubtitleTrack? {
        media?.subtitleTracks.first { $0.id == selectedSubtitleID }
    }

    func load(url: URL) {
        status = .probing
        guard let tools = FFmpegTools.detect(searchPaths: FFmpegTools.searchPaths) else {
            status = .failed("ffmpeg introuvable")
            return
        }
        self.tools = tools
        do {
            let media = try MediaProbe(ffprobe: tools.ffprobe).probe(url: url)
            self.media = media
            selectedAudioID = media.audioTracks.first?.id
            selectedSubtitleID = nil
            status = .ready
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func selectSubtitle(id: Int?) {
        guard let id else {
            selectedSubtitleID = nil
            return
        }
        guard let track = media?.subtitleTracks.first(where: { $0.id == id }),
              track.isSupported
        else { return }
        if !track.isBitmap && !(tools?.supportsTextSubtitles ?? false) { return }
        selectedSubtitleID = id
    }

    func refreshDevices() {
        guard !isScanning else { return }
        isScanning = true
        Task.detached { [weak self] in
            let found = SSDP.discover(timeout: 3)
            var described: [UPnPDevice] = []
            for device in found {
                if let fetched = try? await DeviceDescription.fetch(device) {
                    described.append(fetched)
                } else {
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
        guard let media, let device = selectedDevice, let tools else { return }
        status = .starting
        let plan = PlaybackPlanner().plan(
            media: media, audio: selectedAudio, subtitle: selectedSubtitle)
        do {
            let mime: String
            switch plan {
            case .direct(let url, let directMime):
                server.source = .file(url, mime: directMime)
                mime = directMime
            case .ffmpeg(let arguments, let streamMime):
                let process = FFmpegProcess()
                process.onExit = { [weak self] code in
                    Task { @MainActor in
                        guard let self, self.isCasting else { return }
                        if code == 0 {
                            self.stop()   // fin normale du flux
                        } else {
                            self.fail("ffmpeg s'est arrêté (code \(code)).")
                        }
                    }
                }
                let handle = try process.start(executable: tools.ffmpeg, arguments: arguments)
                ffmpeg = process
                server.source = .stream(handle, mime: streamMime)
                mime = streamMime
            }
            try server.start()

            let ip = Self.localIP(towards: device.ip)
            let ext = mime == "video/x-matroska" ? "mkv" : (mime == "video/mp4" ? "mp4" : "ts")
            let url = "http://\(ip):\(server.port)/stream.\(ext)"
            let transport = AVTransport(device: device)
            self.transport = transport
            let metadata = DIDL.metadata(
                title: media.url.deletingPathExtension().lastPathComponent,
                url: url,
                mime: mime,
                size: media.size,
                duration: Self.durationString(media.duration))

            Task {
                do {
                    try await transport.setURI(url: url, metadata: metadata)
                    try await transport.play()
                    self.status = .casting
                    self.startPolling(transport: transport)
                } catch {
                    self.fail(error.localizedDescription)
                }
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        if let transport {
            Task { try? await transport.stop() }
        }
        transport = nil
        server.stop()
        server.source = nil
        ffmpeg?.stop()
        ffmpeg = nil
        status = media != nil ? .ready : .idle
    }

    private func fail(_ message: String) {
        pollTask?.cancel()
        pollTask = nil
        transport = nil
        server.stop()
        server.source = nil
        ffmpeg?.stop()
        ffmpeg = nil
        status = .failed(message)
    }

    private func startPolling(transport: AVTransport) {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var sawPlaying = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self else { return }
                let state = (try? await transport.transportState()) ?? "?"
                if state == "PLAYING" { sawPlaying = true }
                if sawPlaying && (state == "STOPPED" || state == "NO_MEDIA_PRESENT") {
                    self.stop()
                    return
                }
            }
        }
    }

    private static func localIP(towards host: String) -> String {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return "127.0.0.1" }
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
        guard connected == 0 else { return "127.0.0.1" }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else { return "127.0.0.1" }
        return String(cString: inet_ntoa(local.sin_addr))
    }

    private static func durationString(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}