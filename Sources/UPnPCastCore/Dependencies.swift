import Foundation
import Combine

enum DependencyStatus: Equatable {
    case ok(ffmpeg: URL)
    case missingFFmpeg
    case missingLibass(ffmpeg: URL)
    case missingHomebrew

    /// Tout est là : aucun bandeau.
    var needsAttention: Bool {
        if case .ok = self { return false }
        return true
    }

    /// Sans ffmpeg, ni l'analyse ni la conversion ne fonctionnent.
    var isBlocking: Bool {
        switch self {
        case .missingFFmpeg, .missingHomebrew: return true
        case .ok, .missingLibass: return false
        }
    }

    var title: String {
        switch self {
        case .ok: return ""
        case .missingHomebrew: return "Homebrew n'est pas installé"
        case .missingFFmpeg: return "ffmpeg-full n'est pas installé"
        case .missingLibass: return "Sous-titres texte indisponibles"
        }
    }

    var detail: String {
        switch self {
        case .ok:
            return ""
        case .missingHomebrew:
            return "Installez Homebrew depuis brew.sh, puis relancez UPnPCast."
        case .missingFFmpeg:
            return "Nécessaire pour analyser et convertir les vidéos."
        case .missingLibass:
            return "ffmpeg trouvé sans libass : les sous-titres SRT/ASS resteront désactivés."
        }
    }
}

enum Dependencies {
    static let defaultBrewPaths = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    static func check(searchPaths: [String] = FFmpegTools.searchPaths,
                      brewPaths: [String] = defaultBrewPaths) -> DependencyStatus {
        let hasBrew = brewPaths.contains { FileManager.default.isExecutableFile(atPath: $0) }
        return classify(tools: FFmpegTools.detect(searchPaths: searchPaths), hasBrew: hasBrew)
    }

    static func classify(tools: FFmpegTools?, hasBrew: Bool) -> DependencyStatus {
        guard let tools else { return hasBrew ? .missingFFmpeg : .missingHomebrew }
        guard tools.supportsTextSubtitles else { return .missingLibass(ffmpeg: tools.ffmpeg) }
        return .ok(ffmpeg: tools.ffmpeg)
    }
}

/// Lance le install.sh embarqué et remonte sa sortie.
@MainActor
final class DependencyInstaller: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var log = ""
    @Published private(set) var exitCode: Int32?

    private var process: Process?

    var scriptURL: URL? {
        Bundle.main.url(forResource: "install", withExtension: "sh")
    }

    var canInstall: Bool { scriptURL != nil }

    func install() {
        guard !isRunning, let script = scriptURL else { return }
        isRunning = true
        exitCode = nil
        log = ""

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        var environment = ProcessInfo.processInfo.environment
        // Une app GUI n'hérite pas du PATH du shell : brew doit être trouvé explicitement.
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.log += text }
        }
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                self?.isRunning = false
                self?.exitCode = finished.terminationStatus
            }
        }

        self.process = process
        do {
            try process.run()
        } catch {
            isRunning = false
            log = "Impossible de lancer l'installation : \(error.localizedDescription)"
        }
    }

    func cancel() {
        process?.terminate()
        process = nil
        isRunning = false
    }
}
