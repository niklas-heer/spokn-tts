import Foundation

/// `spokn://` URLs let launchers such as Keywink drive the reader without a global shortcut.
enum Automation {
    enum Action: Equatable {
        case readSelection
        case read(String)
        case paste
        case toggle
        case stop
        case show
        case checkForUpdates
        case unknown(String)
    }
    static let scheme = "spokn"
    static let commands = ["read-selection", "read?text=…", "paste", "toggle", "stop", "show", "check-updates"]

    static func parse(_ url: URL) -> Action? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let command = url.host?.lowercased() ?? ""
        switch command {
        case "read-selection": return .readSelection
        case "read":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let text = items.first(where: { $0.name == "text" })?.value ?? ""
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .show : .read(text)
        case "paste": return .paste
        case "toggle": return .toggle
        case "stop": return .stop
        case "", "show": return .show
        case "check-updates": return .checkForUpdates
        default: return .unknown(command)
        }
    }
}

/// Sparkle starts only for bundles built with an HTTPS feed and a valid Ed25519 public key.
enum UpdateFeed {
    static func isConfigured(_ info: [String: Any]) -> Bool {
        guard let feed = info["SUFeedURL"] as? String, let url = URL(string: feed),
              url.scheme == "https", url.host?.isEmpty == false,
              let key = info["SUPublicEDKey"] as? String,
              let bytes = Data(base64Encoded: key), bytes.count == 32 else { return false }
        return true
    }
}
