import Foundation

enum ExternalSubtitleError: LocalizedError {
    case unsupportedFormat(String)
    case downloadFailed(String)
    case tooLarge
    case normalizationFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let detail): return detail
        case .downloadFailed(let detail): return detail
        case .tooLarge: return "Fichier trop volumineux (5 Mo maximum)."
        case .normalizationFailed(let detail): return "Sous-titre illisible : \(detail)"
        }
    }
}

enum ExternalSubtitle {
    static let supportedExtensions: Set<String> = ["srt", "ass", "ssa", "vtt"]
    static let maxBytes = 5_000_000

    /// SRT téléchargés : souvent UTF-8, parfois Windows-1252 (accents français).
    static func detectEncoding(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return "UTF-8" }
        if data.starts(with: [0xFF, 0xFE]) { return "UTF-16LE" }
        if data.starts(with: [0xFE, 0xFF]) { return "UTF-16BE" }
        if String(data: data, encoding: .utf8) != nil { return "UTF-8" }
        return "WINDOWS-1252"
    }

    /// Extension réelle : celle de l'URL, sinon déduite du contenu.
    static func fileExtension(for url: URL, data: Data) -> String? {
        let ext = url.pathExtension.lowercased()
        if supportedExtensions.contains(ext) { return ext }
        let head = String(decoding: data.prefix(128), as: UTF8.self)
        if head.contains("[Script Info]") { return "ass" }
        if head.contains("WEBVTT") { return "vtt" }
        if head.contains("-->") { return "srt" }
        return nil
    }

    /// Convertit n'importe quel sous-titre texte en ASS UTF-8, décalage appliqué.
    /// ffmpeg ne sait pas lire une URL dans le filtre `subtitles` : il faut un fichier local.
    static func normalize(source: URL, encoding: String, offset: Double,
                          ffmpeg: URL, directory: URL) throws -> URL {
        let output = directory.appendingPathComponent("\(UUID().uuidString).ass")
        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = [
            "-hide_banner", "-loglevel", "error",
            "-sub_charenc", encoding,
            "-itsoffset", String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), offset),
            "-i", source.path,
            "-c:s", "ass", "-y", output.path,
        ]
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ExternalSubtitleError.normalizationFailed(error.localizedDescription)
        }
        let data = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: output.path)
        else {
            let message = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExternalSubtitleError.normalizationFailed(message.isEmpty ? "ffmpeg a échoué" : message)
        }
        return output
    }

    static func download(_ url: URL, to directory: URL) async throws -> URL {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw ExternalSubtitleError.downloadFailed("L'adresse doit commencer par http:// ou https://.")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("UPnPCast/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ExternalSubtitleError.downloadFailed("Le serveur a répondu HTTP \(http.statusCode).")
        }
        guard data.count <= maxBytes else { throw ExternalSubtitleError.tooLarge }
        guard let ext = fileExtension(for: url, data: data) else {
            throw ExternalSubtitleError.unsupportedFormat("Format non reconnu (SRT, ASS ou VTT attendu).")
        }
        let destination = directory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        try data.write(to: destination)
        return destination
    }
}
