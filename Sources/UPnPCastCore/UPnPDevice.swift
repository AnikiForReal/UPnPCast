import Foundation

struct UPnPDevice: Identifiable, Hashable {
    let uuid: String
    var name: String
    let ip: String
    let location: URL
    var controlURL: URL?
    var serviceType: String?
    var id: String { uuid }
}

func rxFirst(_ text: String, _ pattern: String, group: Int = 1) -> String? {
    guard let re = try? NSRegularExpression(
        pattern: pattern,
        options: [.caseInsensitive, .dotMatchesLineSeparators]),
        let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
        match.numberOfRanges > group,
        let range = Range(match.range(at: group), in: text)
    else { return nil }
    return String(text[range])
}

func rxAll(_ text: String, _ pattern: String, group: Int = 1) -> [String] {
    guard let re = try? NSRegularExpression(
        pattern: pattern,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    else { return [] }
    return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
        guard $0.numberOfRanges > group, let range = Range($0.range(at: group), in: text)
        else { return nil }
        return String(text[range])
    }
}

func xmlEscape(_ value: String) -> String {
    value.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}