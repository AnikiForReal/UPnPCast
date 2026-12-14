import SwiftUI
import UniformTypeIdentifiers

public struct ContentView: View {
    @StateObject private var model = CastViewModel()
    @StateObject private var installer = DependencyInstaller()
    @State private var dependency: DependencyStatus?
    @State private var showURLSheet = false
    @State private var subtitleURL = ""

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            dependencyBanner
            dropZone
            if let media = model.media {
                mediaSummary(media)
                Text(model.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                trackPickers(media)
            }
            devicePicker
            playbackControls
            Text(statusText)
                .font(.callout)
                .foregroundStyle(statusColor)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let notice = model.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 500)
        .onAppear {
            model.refreshDevices()
            dependency = Dependencies.check()
        }
        .onChange(of: installer.exitCode) { code in
            if code == 0 { dependency = Dependencies.check() }
        }
        .sheet(isPresented: $showURLSheet) { urlSheet }
    }

    private var urlSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sous-titre depuis une URL").font(.headline)
            TextField("https://exemple.com/film.srt", text: $subtitleURL)
                .textFieldStyle(.roundedBorder)
                .frame(width: 380)
            HStack {
                Spacer()
                Button("Annuler") { showURLSheet = false }
                Button("Ajouter") {
                    let trimmed = subtitleURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let url = URL(string: trimmed) {
                        model.addExternalSubtitle(url: url)
                        showURLSheet = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(URL(string: subtitleURL.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
            }
        }
        .padding(20)
    }

    @ViewBuilder
    private var dependencyBanner: some View {
        if let dependency, dependency.needsAttention {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: dependency.isBlocking
                          ? "exclamationmark.triangle.fill" : "info.circle")
                        .foregroundStyle(dependency.isBlocking ? .red : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dependency.title).font(.callout).bold()
                        Text(dependency.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if installer.canInstall && !installer.isRunning {
                        Button("Installer") { installer.install() }
                    }
                    Button("Copier la commande") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("brew install ffmpeg-full", forType: .string)
                    }
                }
                if installer.isRunning || !installer.log.isEmpty {
                    ScrollView {
                        Text(installer.log.isEmpty ? "Démarrage…" : installer.log)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 110)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.06)))
                }
                if installer.isRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Installation en cours…").font(.caption)
                        Spacer()
                        Button("Annuler") { installer.cancel() }
                    }
                } else if let code = installer.exitCode, code != 0 {
                    Text("L'installation a échoué (code \(code)).")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(.orange.opacity(0.08)))
        }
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
            Picker("Piste audio", selection: Binding(
                get: { model.selectedAudioID },
                set: { model.selectAudio(id: $0) })) {
                ForEach(media.audioTracks) { track in
                    Text(track.displayName).tag(Optional(track.id))
                }
            }
            HStack {
                Picker("Sous-titres", selection: Binding(
                    get: { model.selectedSubtitleID },
                    set: { model.selectSubtitle(id: $0) })) {
                    Text("Aucun").tag(Int?.none)
                    ForEach(model.availableSubtitles) { track in
                        Text(track.displayName).tag(Optional(track.id))
                    }
                }
                Menu {
                    Button("Fichier…") { chooseSubtitleFile() }
                    Button("Depuis une URL…") { showURLSheet = true }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Ajouter un sous-titre externe")
            }
            if model.selectedSubtitleIsExternal {
                Stepper(value: $model.subtitleOffset, in: -30...30, step: 0.5) {
                    Text("Décalage : \(String(format: "%+.1f", model.subtitleOffset)) s")
                        .font(.caption)
                }
            }
        }
        .pickerStyle(.menu)
    }

    private var devicePicker: some View {
        HStack {
            Picker("TV", selection: Binding(
                get: { model.selectedDeviceID },
                set: { model.selectDevice(id: $0) })) {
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

    private var playbackControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.status == .converting {
                ProgressView(value: model.conversionProgress)
            } else if model.isCasting {
                ProgressView(value: model.position, total: max(model.duration, 1))
                HStack {
                    Text(durationText(model.position))
                    Spacer()
                    Text(durationText(model.duration))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if model.isTranscoding {
                    ProgressView(value: model.conversionProgress)
                        .controlSize(.small)
                    Text("Conversion \(Int(model.conversionProgress * 100)) % — avance/retour limité")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Caster") { model.cast() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCast)
                Button(model.isPaused ? "Reprendre" : "Pause") { model.togglePause() }
                    .disabled(model.status != .casting)
                Button("+10 s") { model.skip(by: 10) }
                    .disabled(!model.canSeek)
                    .help(model.isCasting && !model.isSeekable
                          ? "Indisponible pendant la conversion à la volée — cocher « Convertir d'abord »"
                          : "Avancer de 10 secondes")
                Button("Arrêter") { model.stop() }
                    .disabled(!model.isCasting)
                Spacer()
                if model.hasVolumeControl && model.isCasting {
                    Image(systemName: "speaker.wave.2")
                        .foregroundStyle(.secondary)
                    Slider(value: Binding(
                        get: { model.volume },
                        set: { model.setVolume($0) }), in: 0...100)
                        .frame(width: 120)
                }
            }
            if model.needsConversion {
                Toggle("Convertir d'abord (permet d'avancer et de reculer)", isOn: $model.prepareForSeek)
                    .font(.caption)
                    .disabled(model.isCasting)
            }
        }
    }

    private var statusText: String {
        switch model.status {
        case .idle: return "Dépose une vidéo"
        case .probing: return "Analyse…"
        case .ready: return "Prêt"
        case .starting: return "Préparation…"
        case .casting: return model.isTranscoding
            ? "Lecture sur la TV · conversion \(Int(model.conversionProgress * 100)) %"
            : "Lecture sur la TV"
        case .downloading: return "Téléchargement du sous-titre…"
        case .converting: return "Conversion… \(Int(model.conversionProgress * 100)) %"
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

    private func chooseSubtitleFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["srt", "ass", "ssa", "vtt"]
            .compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.addExternalSubtitle(fileURL: url)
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
