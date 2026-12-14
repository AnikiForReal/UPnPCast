import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @StateObject private var model = CastViewModel()

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            dropZone
            if let media = model.media {
                mediaSummary(media)
                trackPickers(media)
            }
            devicePicker
            actions
            Text(statusText)
                .font(.callout)
                .foregroundStyle(statusColor)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 420)
        .onAppear { model.refreshDevices() }
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: "tv.and.mediabox")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(model.media?.url.lastPathComponent ?? "Dépose une vidéo ici")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Choisir un fichier…") { chooseFile() }
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                .foregroundStyle(.quaternary))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in model.load(url: url) }
            }
            return true
        }
    }

    private func mediaSummary(_ media: MediaFile) -> some View {
        HStack(spacing: 12) {
            Label(durationText(media.duration), systemImage: "clock")
            Label("\(media.width)×\(media.height)", systemImage: "rectangle")
            Label(media.videoCodec.uppercased(), systemImage: "film")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func trackPickers(_ media: MediaFile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Piste audio", selection: $model.selectedAudioID) {
                ForEach(media.audioTracks) { track in
                    Text(track.displayName).tag(Optional(track.id))
                }
            }
            Picker("Sous-titres", selection: Binding(
                get: { model.selectedSubtitleID },
                set: { model.selectSubtitle(id: $0) })) {
                Text("Aucun").tag(Int?.none)
                ForEach(model.availableSubtitles) { track in
                    Text(track.displayName).tag(Optional(track.id))
                }
            }
        }
        .pickerStyle(.menu)
    }

    private var devicePicker: some View {
        HStack {
            Picker("TV", selection: $model.selectedDeviceID) {
                if model.devices.isEmpty {
                    Text("Aucune TV détectée").tag(String?.none)
                }
                ForEach(model.devices) { device in
                    Text(device.name).tag(Optional(device.uuid))
                }
            }
            .pickerStyle(.menu)
            Button {
                model.refreshDevices()
            } label: {
                if model.isScanning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .disabled(model.isScanning)
            .help("Rechercher les téléviseurs")
        }
    }

    private var actions: some View {
        HStack {
            Button("Caster") { model.cast() }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canCast)
            Button("Arrêter") { model.stop() }
                .disabled(!model.isCasting)
            Spacer()
        }
    }

    private var statusText: String {
        switch model.status {
        case .idle: return "Dépose une vidéo"
        case .probing: return "Analyse…"
        case .ready: return "Prêt"
        case .starting: return "Préparation…"
        case .casting: return "Lecture sur la TV"
        case .failed(let message): return message
        }
    }

    private var statusColor: Color {
        if case .failed = model.status { return .red }
        return .secondary
    }

    private func durationText(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            UTType(filenameExtension: "mp4"), UTType(filenameExtension: "mkv"),
            UTType(filenameExtension: "avi"), UTType(filenameExtension: "mov"),
            UTType(filenameExtension: "webm"), UTType(filenameExtension: "m4v"),
            UTType(filenameExtension: "ts"), UTType(filenameExtension: "m2ts"),
            UTType(filenameExtension: "wmv"), UTType(filenameExtension: "flv"),
            UTType(filenameExtension: "mpg"), UTType(filenameExtension: "mpeg"),
        ].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.load(url: url)
    }
}
