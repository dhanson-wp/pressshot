import Foundation

/// Use one mapping in settings, capture overrides, and completion. Keep explicit
/// local/editor preferences; the connected build defaults to upload after Stop.
enum PressShotRecordingBehavior {
    static var values: [String] {
        #if OFFLINE
        return ["editor", "finder", "clipboard", "save"]
        #else
        return ["upload", "editor", "finder", "clipboard", "save"]
        #endif
    }
    static func value(_ stored: String?) -> String {
        guard let stored, values.contains(stored) else { return values[0] }
        return stored
    }
    static func current(_ defaults: UserDefaults = .standard) -> String {
        value(defaults.string(forKey: "recordingOnStop"))
    }
    static func effective(_ requested: String, isGIF: Bool, primary: String? = nil) -> String {
        // Record GIF follows the same choice as video. With "upload" the GIF
        // is converted and sent; the MP4 take stays in the recording library.
        // A primary that can't take a GIF opens the editor instead of failing.
        isGIF && requested == "upload" && primary.map(uploadsGIF) == false ? "editor" : requested
    }
    /// WordPress.com sites take screenshots only for now, so a GIF has nowhere to go there.
    static func uploadsGIF(to provider: String) -> Bool { !provider.hasPrefix("wpcom:") }
    static func index(_ stored: String?) -> Int { values.firstIndex(of: value(stored)) ?? 0 }
    static var titles: [String] {
        values.map { value in
            switch value {
            case "upload": return L("Upload and copy link")
            case "finder": return L("Show in Finder")
            case "clipboard": return L("Copy to clipboard")
            case "save": return L("Save + copy to clipboard")
            default: return L("Open editor")
            }
        }
    }
}
