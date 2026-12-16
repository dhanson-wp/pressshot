import Cocoa

/// A capture tool that can sit at the top of the menu bar menu.
/// Case order is the order unticked tools take in Settings.
enum PressShotMenuTool: String, CaseIterable {
    case screenshot, markup, record, gif, fullScreen, recordFullScreen, scroll, text, openImage

    var title: String {
        switch self {
        case .screenshot: return "Screenshot"
        case .markup: return "Screenshot with markup"
        case .record: return "Record screen…"
        case .gif: return "Record GIF"
        case .fullScreen: return "Capture full screen"
        case .recordFullScreen: return "Record full screen"
        case .scroll: return "Scrolling capture"
        case .text: return "Capture text"
        case .openImage: return "Open image…"
        }
    }

    var symbolName: String {
        switch self {
        case .screenshot: return "camera"
        case .markup: return "pencil.tip.crop.circle"
        case .record: return "video"
        case .gif: return "photo.stack"
        case .fullScreen: return "desktopcomputer"
        case .recordFullScreen: return "menubar.dock.rectangle"
        case .scroll: return "scroll"
        case .text: return "text.viewfinder"
        case .openImage: return "photo.on.rectangle.angled"
        }
    }

    /// The shortcut shown beside the tool. Open image has none.
    var hotkeySlot: HotkeyManager.HotkeySlot? {
        switch self {
        case .screenshot: return .quickCapture
        case .markup: return .captureArea
        case .record: return .recordArea
        case .gif: return .recordGIF
        case .fullScreen: return .captureFullScreen
        case .recordFullScreen: return .recordScreen
        case .scroll: return .scrollCapture
        case .text: return .captureOCR
        case .openImage: return nil
        }
    }
}

/// Which tools a person keeps at the top of the menu, and in what order.
/// The rest stay under More capture tools and keep their shortcuts.
enum PressShotMenuShortcuts {
    static let userDefaultsKey = "pressShotMenuShortcuts"
    /// Enough for the tools someone reaches for daily without rebuilding the long inherited menu.
    static let maximum = 5
    static let defaultTools: [PressShotMenuTool] = [.screenshot, .markup, .record, .gif]

    static func shown(defaults: UserDefaults = .standard) -> [PressShotMenuTool] {
        guard let saved = defaults.stringArray(forKey: userDefaultsKey) else { return defaultTools }
        var result: [PressShotMenuTool] = []
        for tool in saved.compactMap(PressShotMenuTool.init(rawValue:)) where !result.contains(tool) {
            result.append(tool)
        }
        // The menu always opens with a capture action.
        return result.isEmpty ? defaultTools : Array(result.prefix(maximum))
    }

    static func hidden(defaults: UserDefaults = .standard) -> [PressShotMenuTool] {
        let top = shown(defaults: defaults)
        return PressShotMenuTool.allCases.filter { !top.contains($0) }
    }

    static func canShow(_ tool: PressShotMenuTool, defaults: UserDefaults = .standard) -> Bool {
        let top = shown(defaults: defaults)
        return !top.contains(tool) && top.count < maximum
    }

    static func canHide(_ tool: PressShotMenuTool, defaults: UserDefaults = .standard) -> Bool {
        let top = shown(defaults: defaults)
        return top.contains(tool) && top.count > 1
    }

    /// Returns false when the change is refused: a sixth tool, or the last one.
    @discardableResult
    static func set(_ tool: PressShotMenuTool, shown show: Bool, defaults: UserDefaults = .standard) -> Bool {
        var top = shown(defaults: defaults)
        if show {
            guard canShow(tool, defaults: defaults) else { return false }
            top.append(tool)
        } else {
            guard canHide(tool, defaults: defaults) else { return false }
            top.removeAll { $0 == tool }
        }
        save(top, defaults: defaults)
        return true
    }

    static func move(_ tool: PressShotMenuTool, by offset: Int, defaults: UserDefaults = .standard) {
        var top = shown(defaults: defaults)
        guard let index = top.firstIndex(of: tool) else { return }
        let target = min(max(index + offset, 0), top.count - 1)
        guard target != index else { return }
        top.insert(top.remove(at: index), at: target)
        save(top, defaults: defaults)
    }

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: userDefaultsKey)
    }

    private static func save(_ tools: [PressShotMenuTool], defaults: UserDefaults) {
        defaults.set(tools.map(\.rawValue), forKey: userDefaultsKey)
    }
}
