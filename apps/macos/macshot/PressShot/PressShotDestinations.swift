import Cocoa

struct PressShotDestination: Equatable {
    let id: String
    let title: String
}

/// Set when someone turns Primary off, so a new connection doesn't quietly become primary.
let pressShotPrimaryOptOutKey = "pressshotPrimaryOptOut"

/// Capture-scoped selections never change the configured primary destination.
struct PressShotDestinationSelection: Equatable {
    let primaryID: String?
    private(set) var selectedIDs: Set<String>
    /// Picks in the order they were made, so the first pick can stand in for a missing primary.
    private(set) var pickedIDs: [String]

    init(primaryID: String?, additionalIDs: Set<String> = []) {
        self.primaryID = primaryID
        selectedIDs = additionalIDs
        pickedIDs = additionalIDs.sorted()
        if let primaryID { selectedIDs.insert(primaryID) }
    }

    /// The destination whose link is copied: the primary, or with no primary, the first pick.
    var linkID: String? { primaryID ?? pickedIDs.first }

    mutating func setSelected(_ selected: Bool, id: String) {
        guard id != primaryID else { return }
        if selected {
            if selectedIDs.insert(id).inserted { pickedIDs.append(id) }
        } else {
            selectedIDs.remove(id); pickedIDs.removeAll { $0 == id }
        }
    }
}

@MainActor
enum PressShotDestinations {
    static var available: [PressShotDestination] {
        #if !OFFLINE
        var result = WordPressDestinationsStore.shared.destinations.map { PressShotDestination(id: $0.providerID, title: $0.title) }
        result += WPComDestinationsStore.shared.destinations.map { PressShotDestination(id: $0.providerID, title: $0.title) }
        if GoogleDriveUploader.shared.isSignedIn {
            result.append(.init(id: "gdrive", title: "Google Drive"))
        }
        if S3Uploader.shared.isConfigured {
            result.append(.init(id: "s3", title: "S3-compatible storage"))
        }
        if CloudupUploader.shared.isSignedIn {
            result.append(.init(id: CloudupUploader.providerID, title: "Cloudup"))
        }
        // imgbb is public hosting. Never silently select it on a fresh install.
        if UserDefaults.standard.string(forKey: "uploadProvider") == "imgbb" {
            result.append(.init(id: "imgbb", title: "imgbb (public image hosting)"))
        }
        return result
        #else
        return []
        #endif
    }

    static var primary: PressShotDestination? {
        guard let id = UserDefaults.standard.string(forKey: "uploadProvider") else { return nil }
        return available.first { $0.id == id }
    }

    static let chooseDestinationMessage = "No primary destination is set. Choose one in Upload destinations."
    /// Shown when the primary destination can't take recordings. Names Cloudup only in builds
    /// that carry a Cloudup app, so a release without it never points people at it.
    static func recordingDestinationsMessage(cloudupAvailable: Bool) -> String {
        let choices = cloudupAvailable ? "WordPress, Cloudup, Google Drive, or S3" : "WordPress, Google Drive, or S3"
        return "Choose \(choices) as the primary destination for recordings."
    }

    /// A new connection becomes primary only when nothing is primary and nobody turned Primary off.
    static var shouldAutoAssignPrimary: Bool {
        primary == nil && !UserDefaults.standard.bool(forKey: pressShotPrimaryOptOutKey)
    }

    /// Pass nil to leave no primary; each capture then asks where it goes.
    static func setPrimary(_ id: String?, defaults: UserDefaults = .standard) {
        if let id {
            defaults.set(id, forKey: "uploadProvider")
            defaults.removeObject(forKey: pressShotPrimaryOptOutKey)
        } else {
            defaults.removeObject(forKey: "uploadProvider")
            defaults.set(true, forKey: pressShotPrimaryOptOutKey)
        }
        NotificationCenter.default.post(name: WordPressDestinationsStore.changed, object: nil)
    }

    static var libraryURL: URL? {
        guard let value = UserDefaults.standard.string(forKey: "pressshotLibraryURL"),
              let url = URL(string: value), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}

@MainActor
final class PressShotDestinationPopover: NSViewController {
    var selection: PressShotDestinationSelection
    var onSelection: ((PressShotDestinationSelection) -> Void)?
    var onSettings: (() -> Void)?
    /// Set when Save needs a choice first (no primary, nothing picked). The popover then
    /// shows Upload, enabled once something is checked, and Keep on this Mac.
    var onUpload: (() -> Void)?
    var onKeepLocal: (() -> Void)?
    private let destinations: [PressShotDestination]
    private var uploadButton: NSButton?
    private static let width: CGFloat = 295

    init(destinations: [PressShotDestination], selection: PressShotDestinationSelection) {
        self.destinations = destinations
        self.selection = selection
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func note(_ text: String, size: CGFloat = 11, secondary: Bool = true) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size)
        if secondary { label.textColor = .secondaryLabelColor }
        label.preferredMaxLayoutWidth = 250
        return label
    }

    override func loadView() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 13
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        let hasPrimary = selection.primaryID != nil
        let heading = NSTextField(labelWithString: hasPrimary || destinations.isEmpty ? "Upload this capture to" : "Choose where this capture goes")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(heading)
        if destinations.isEmpty {
            stack.addArrangedSubview(note("Connect a destination in Settings. Until then, Save keeps your capture on this Mac.", size: 12, secondary: false))
        }
        for destination in destinations {
            let isPrimary = destination.id == selection.primaryID
            let button = NSButton(checkboxWithTitle: destination.title + (isPrimary ? " · Primary" : ""), target: self, action: #selector(toggle(_:)))
            button.identifier = .init(destination.id)
            button.state = selection.selectedIDs.contains(destination.id) ? .on : .off
            button.isEnabled = !isPrimary
            button.setAccessibilityLabel(button.title)
            // Long site addresses truncate instead of widening the popover,
            // so every checkbox stays on the same left edge. The full name is in the tooltip.
            button.lineBreakMode = .byTruncatingMiddle
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.toolTip = button.title
            stack.addArrangedSubview(button)
            button.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - stack.edgeInsets.left - stack.edgeInsets.right).isActive = true
        }
        if !destinations.isEmpty {
            stack.addArrangedSubview(note(hasPrimary ? "Only the successful primary upload changes the clipboard link." : "No primary is set. The first destination you check copies its link."))
        }
        if onUpload != nil {
            let keep = NSButton(title: "Keep on this Mac", target: self, action: #selector(keepLocal))
            keep.bezelStyle = .rounded
            let upload = NSButton(title: "Upload", target: self, action: #selector(upload))
            upload.bezelStyle = .rounded; upload.keyEquivalent = "\r"
            uploadButton = upload
            let actions = NSStackView(views: [keep, upload]); actions.spacing = 8
            stack.addArrangedSubview(actions)
            refreshUpload()
        } else {
            let settings = NSButton(title: "Upload destinations…", target: self, action: #selector(openSettings))
            settings.bezelStyle = .rounded
            stack.addArrangedSubview(settings)
        }
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view = stack
        preferredContentSize = NSSize(width: Self.width, height: stack.fittingSize.height)
    }
    private func refreshUpload() { uploadButton?.isEnabled = selection.linkID != nil }
    @objc private func toggle(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        selection.setSelected(sender.state == .on, id: id)
        onSelection?(selection)
        refreshUpload()
    }
    @objc private func openSettings() { onSettings?() }
    @objc private func upload() { onUpload?() }
    @objc private func keepLocal() { onKeepLocal?() }
}
