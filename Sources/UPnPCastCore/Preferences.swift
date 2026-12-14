import Foundation

/// Préférences persistantes : dernière TV, langues choisies, position de reprise.
enum Preferences {
    private static let defaults = UserDefaults.standard
    private static let deviceKey = "deviceUUID"
    private static let audioKey = "audioLanguage"
    private static let subtitleKey = "subtitleLanguage"

    static var deviceUUID: String? {
        get { defaults.string(forKey: deviceKey) }
        set { defaults.set(newValue, forKey: deviceKey) }
    }

    static var audioLanguage: String? {
        get { defaults.string(forKey: audioKey) }
        set { defaults.set(newValue, forKey: audioKey) }
    }

    static var subtitleLanguage: String? {
        get { defaults.string(forKey: subtitleKey) }
        set { defaults.set(newValue, forKey: subtitleKey) }
    }

    /// Clé stable : chemin + taille, pour ne pas confondre deux fichiers homonymes.
    private static func resumeKey(_ media: MediaFile) -> String {
        "resume:\(media.url.path)|\(media.size)"
    }

    static func resumePosition(for media: MediaFile) -> Double {
        defaults.double(forKey: resumeKey(media))
    }

    static func setResumePosition(_ seconds: Double, for media: MediaFile) {
        // Sous 30 s ou dans les 30 dernières secondes : rien à reprendre.
        if seconds < 30 || (media.duration > 0 && seconds > media.duration - 30) {
            defaults.removeObject(forKey: resumeKey(media))
        } else {
            defaults.set(seconds, forKey: resumeKey(media))
        }
    }
}
