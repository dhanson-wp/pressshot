import Cocoa
import AuthenticationServices

private final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

final class WordPressSettingsPane: NSView {
    var showOtherProviders: (() -> Void)?
    private let stack = NSStackView()
    private var connectionSheet: WordPressConnectionSheet?
    #if !OFFLINE
    private var accountSheet: WPComConnectionSheet?
    #endif
    override init(frame: NSRect) {
        super.init(frame: frame)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // Flipped and at least as tall as the window, so short content starts at the top.
        let document = FlippedDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        addSubview(scroll)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.heightAnchor.constraint(greaterThanOrEqualTo: scroll.contentView.heightAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 22),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -22)
        ])
        // Without this the document height is ambiguous: hug the window unless content needs more.
        let hug = document.heightAnchor.constraint(equalTo: scroll.contentView.heightAnchor)
        hug.priority = .defaultLow; hug.isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: WordPressDestinationsStore.changed, object: nil)
        #if !OFFLINE
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: CloudupUploader.changed, object: nil)
        #endif
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }
    private func label(_ text: String, size: CGFloat = 12, bold: Bool = false, secondary: Bool = false, width: CGFloat = 540) -> NSTextField {
        let view = NSTextField(wrappingLabelWithString: text)
        view.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if secondary { view.textColor = .secondaryLabelColor }
        view.preferredMaxLayoutWidth = width
        return view
    }
    private func separator() {
        let line = NSBox(); line.boxType = .separator
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    /// One destination: name and details on the left, then Primary, then the row's own actions.
    /// Primary is a checkbox, so turning it off leaves no primary and each capture asks.
    /// The text column has a fixed width and long lines (site URLs) truncate in the middle,
    /// so Primary and the buttons line up in the same column on every row.
    private func destinationRow(title: String, detail: String?, id: String, actions: [NSButton]) {
        let columnWidth: CGFloat = 280
        var lines = [singleLine(title, size: 13, bold: true, truncation: .byTruncatingTail)]
        for line in detail?.components(separatedBy: "\n") ?? [] {
            lines.append(singleLine(line, size: 11, secondary: true, truncation: .byTruncatingMiddle))
        }
        let text = NSStackView(views: lines)
        text.orientation = .vertical; text.alignment = .leading; text.spacing = 3
        text.widthAnchor.constraint(equalToConstant: columnWidth).isActive = true
        for line in lines { line.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor).isActive = true }
        let primary = NSButton(checkboxWithTitle: "Primary", target: self, action: #selector(primaryToggled(_:)))
        primary.identifier = NSUserInterfaceItemIdentifier(id)
        primary.state = UserDefaults.standard.string(forKey: "uploadProvider") == id ? .on : .off
        primary.setAccessibilityLabel("Primary destination: " + title)
        primary.toolTip = "Your primary destination copies its link after each upload."
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [text, primary] + actions + [spacer])
        row.spacing = 10; row.alignment = .centerY; row.distribution = .fill
        separator()
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    /// A one-line label that truncates instead of wrapping or widening its column.
    /// The full text stays available as a tooltip.
    private func singleLine(_ text: String, size: CGFloat, bold: Bool = false, secondary: Bool = false, truncation: NSLineBreakMode) -> NSTextField {
        let view = NSTextField(labelWithString: text)
        view.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        if secondary { view.textColor = .secondaryLabelColor }
        view.lineBreakMode = truncation
        view.cell?.truncatesLastVisibleLine = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.toolTip = text
        return view
    }
    private func button(_ title: String, action: Selector, id: String? = nil) -> NSButton {
        let b = NSButton(title: title, target: self, action: action); b.bezelStyle = .rounded
        b.identifier = id.map { NSUserInterfaceItemIdentifier($0) }; return b
    }
    @objc private func refresh() {
        for view in stack.arrangedSubviews { stack.removeArrangedSubview(view); view.removeFromSuperview() }
        stack.addArrangedSubview(label("Upload destinations", size: 20, bold: true))
        stack.addArrangedSubview(label("Choose where captures go. Your primary destination copies its link after each upload. Turn Primary off to choose a destination for each capture."))
        var hasWordPressDestination = !WordPressDestinationsStore.shared.destinations.isEmpty
        #if !OFFLINE
        hasWordPressDestination = hasWordPressDestination || !WPComDestinationsStore.shared.destinations.isEmpty
        #endif
        if !hasWordPressDestination {
            stack.addArrangedSubview(label("Connect a WordPress site to get started. You'll approve PressShot on the site, and nothing needs to be copied or pasted."))
        }
        for destination in WordPressDestinationsStore.shared.destinations {
            destinationRow(title: destination.title, detail: destination.siteURL.absoluteString + "\nDirect file links · " + destination.username, id: destination.providerID,
                actions: [button("Reconnect", action: #selector(reconnect(_:)), id: destination.providerID), button("Remove…", action: #selector(removeDestination(_:)), id: destination.providerID)])
        }
        #if !OFFLINE
        for destination in WPComDestinationsStore.shared.destinations {
            destinationRow(title: destination.title, detail: "WordPress.com · " + destination.capabilityText + "\n" + destination.username, id: destination.providerID,
                actions: [button("Reconnect", action: #selector(reconnect(_:)), id: destination.providerID), button("Remove…", action: #selector(removeDestination(_:)), id: destination.providerID)])
            let primary = UserDefaults.standard.string(forKey: "uploadProvider") == destination.providerID
            if primary && !destination.hasVideoPress { stack.addArrangedSubview(label("Recordings are saved locally while your primary destination is screenshot-only.", size: 11, secondary: true)) }
        }
        #endif
        if hasWordPressDestination { separator() }
        let add = button("Connect a site", action: #selector(addSite))
        add.keyEquivalent = ""; stack.addArrangedSubview(add)
        stack.addArrangedSubview(label("Direct links follow your WordPress site's media-access rules. A PressShot library and revocable share pages aren't connected in this first version.", size: 11, secondary: true))
        #if !OFFLINE
        addCloudupRows()
        #endif
        for destination in PressShotDestinations.available where !destination.id.hasPrefix("wordpress:") && !destination.id.hasPrefix("wpcom:") && destination.id != "cloudup" {
            destinationRow(title: destination.title, detail: nil, id: destination.id, actions: [])
        }
        let providers = button("Google Drive, imgbb, and S3 settings…", action: #selector(otherProviders))
        stack.addArrangedSubview(providers)
    }
    #if !OFFLINE
    private var cloudupBusy = false
    private var cloudupMessage: String?
    /// Cloudup appears only in builds that carry a Cloudup app.
    private func addCloudupRows() {
        let cloudup = CloudupUploader.shared
        guard cloudup.isConfigured else { return }
        if cloudup.isSignedIn {
            destinationRow(title: "Cloudup", detail: "Unlisted share links · " + (cloudup.username ?? "signed in"), id: CloudupUploader.providerID,
                actions: [button("Disconnect", action: #selector(disconnectCloudup))])
        } else {
            let connect = button(cloudupBusy ? "Waiting for your browser…" : "Connect Cloudup", action: #selector(connectCloudup))
            connect.isEnabled = !cloudupBusy
            stack.addArrangedSubview(connect)
            stack.addArrangedSubview(label(cloudupMessage ?? "Sign in to Cloudup in your browser. Each capture gets its own unlisted share link: anyone with the link can open it.", size: 11))
        }
    }
    @objc private func connectCloudup() {
        guard !cloudupBusy else { return }
        cloudupBusy = true; cloudupMessage = "Approve PressShot in your browser, then return here."
        refresh()
        CloudupUploader.shared.signIn { [weak self] result in
            guard let self else { return }
            cloudupBusy = false
            switch result {
            case .success:
                cloudupMessage = nil
                if PressShotDestinations.shouldAutoAssignPrimary { UserDefaults.standard.set(CloudupUploader.providerID, forKey: "uploadProvider") }
            case .failure(let error):
                cloudupMessage = error.localizedDescription
                // A cancelled sign-in only needs the note. Anything else gets an alert, because the
                // check can fail before the browser opens and the note alone is easy to miss.
                if !CloudupUploader.isCancellation(error), let window {
                    let alert = NSAlert()
                    alert.messageText = "Couldn’t connect Cloudup"
                    alert.informativeText = error.localizedDescription
                    alert.beginSheetModal(for: window)
                }
            }
            refresh()
        }
    }
    @objc private func disconnectCloudup() {
        cloudupMessage = nil
        CloudupUploader.shared.signOut()
    }
    #endif
    @objc private func primaryToggled(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        guard sender.state == .on else { PressShotDestinations.setPrimary(nil); return }
        #if !OFFLINE
        if let d = WPComDestinationsStore.shared.destination(provider: id) { WPComDestinationsStore.shared.makePrimary(d); return }
        #endif
        if let d = WordPressDestinationsStore.shared.destination(provider: id) { WordPressDestinationsStore.shared.makePrimary(d) }
        else { PressShotDestinations.setPrimary(id) }
    }
    /// Confirms, then forgets the site and its Keychain sign-in. Uploaded media stays on the site.
    @objc private func removeDestination(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let window else { return }
        var name: String?
        var remove: (() throws -> Void)?
        if let d = WordPressDestinationsStore.shared.destination(provider: id) {
            name = d.title; remove = { try WordPressDestinationsStore.shared.remove(d) }
        }
        #if !OFFLINE
        if let d = WPComDestinationsStore.shared.destination(provider: id) {
            name = d.title; remove = { try WPComDestinationsStore.shared.remove(d) }
        }
        #endif
        guard let name, let remove else { return }
        let alert = NSAlert()
        alert.messageText = "Remove \(name)?"
        alert.informativeText = "PressShot forgets this site and its saved sign-in on this Mac. Anything you already uploaded stays on the site, and you can connect it again any time."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            do { try remove() } catch {
                let failed = NSAlert()
                failed.messageText = "Couldn’t remove \(name)"
                failed.informativeText = "PressShot couldn’t delete the site's saved sign-in from your Keychain. Try again."
                failed.beginSheetModal(for: window)
            }
        }
    }
    // WordPress.com account sign-in is parked: its loopback callback isn't reliable yet.
    // Every new destination uses the site's own Approve page instead.
    @objc private func addSite() { connect(site: nil) }
    #if !OFFLINE
    private func connectAccount(reconnecting: WPComDestination? = nil) {
        guard let window, accountSheet == nil, connectionSheet == nil else { return }
        let sheet = WPComConnectionSheet(parent: window, reconnecting: reconnecting)
        sheet.onClose = { [weak self] in self?.accountSheet = nil }
        sheet.onDirectSite = { [weak self] in self?.connect(site: nil) }
        accountSheet = sheet; sheet.show()
    }
    #endif
    @objc private func reconnect(_ sender: NSButton) {
        #if !OFFLINE
        if let id = sender.identifier?.rawValue, let d = WPComDestinationsStore.shared.destination(provider: id) { connectAccount(reconnecting: d); return }
        #endif
        guard let id = sender.identifier?.rawValue, let d = WordPressDestinationsStore.shared.destination(provider: id) else { return }
        connect(site: d.siteURL.absoluteString)
    }
    private func connect(site: String?) {
        guard let window, connectionSheet == nil else { return }
        let sheet = WordPressConnectionSheet(parent: window, site: site)
        sheet.onClose = { [weak self] in self?.connectionSheet = nil }
        connectionSheet = sheet; sheet.show()
    }
    @objc private func otherProviders() { showOtherProviders?() }
}

/// Only this sheet owns transient browser credentials; they enter Keychain on Save.
final class WordPressConnectionSheet: NSObject, ASWebAuthenticationPresentationContextProviding, NSWindowDelegate {
    private let parent: NSWindow
    private let panel: NSPanel
    private let content = NSStackView()
    private let heading = NSTextField(labelWithString: "Add WordPress site")
    private let note = NSTextField(wrappingLabelWithString: "Enter the site address, approve PressShot in your browser, then return here.")
    private let siteField = NSTextField()
    private let userField = NSTextField()
    private let passwordField = NSSecureTextField()
    private let primary = NSButton(title: "Connect", target: nil, action: nil)
    private let fallback = NSButton(title: "Use manual connection instead", target: nil, action: nil)
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let client = WordPressClient()
    private var authorization: ASWebAuthenticationSession?
    private var approval: WordPressApproval?
    private var task: Task<Void, Never>?
    private var manual = false
    private var verified: (WordPressDiscovery, WordPressCredential, Int)?
    private var closed = false
    var onClose: (() -> Void)?
    init(parent: NSWindow, site: String?) {
        self.parent = parent
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.title = "Connect WordPress"; panel.delegate = self; panel.isReleasedWhenClosed = false
        let root = NSView(); panel.contentView = root
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(content)
        heading.font = .systemFont(ofSize: 21, weight: .semibold)
        note.font = .systemFont(ofSize: 12); note.preferredMaxLayoutWidth = 552
        siteField.stringValue = site ?? ""; siteField.placeholderString = "https://your-site.example"
        userField.placeholderString = "WordPress username"; passwordField.placeholderString = "Application password"
        for view in [heading, note] { content.addArrangedSubview(view) }
        let siteLabel = NSTextField(labelWithString: "Site address"); content.addArrangedSubview(siteLabel); content.addArrangedSubview(siteField)
        content.addArrangedSubview(userField); content.addArrangedSubview(passwordField)
        userField.isHidden = true; passwordField.isHidden = true
        userField.setAccessibilityLabel("WordPress username"); passwordField.setAccessibilityLabel("WordPress application password")
        siteField.setAccessibilityLabel("WordPress site address")
        for field in [siteField, userField, passwordField] { field.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true }
        primary.target = self; primary.action = #selector(nextStep); primary.bezelStyle = .rounded
        primary.keyEquivalent = "\r"
        fallback.target = self; fallback.action = #selector(useManual); fallback.bezelStyle = .rounded
        content.addArrangedSubview(fallback)
        cancel.target = self; cancel.action = #selector(close); cancel.bezelStyle = .rounded
        let buttons = NSStackView(views: [cancel, primary]); buttons.spacing = 15
        buttons.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(buttons)
        NSLayoutConstraint.activate([content.topAnchor.constraint(equalTo: root.topAnchor, constant: 28), content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28), content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28), buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24), buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20), content.bottomAnchor.constraint(lessThanOrEqualTo: buttons.topAnchor, constant: -18)])
    }
    func show() { parent.beginSheet(panel); panel.makeFirstResponder(siteField) }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { panel }
    @objc private func useManual() {
        manual = true; heading.stringValue = "Connect manually"
        note.stringValue = "Use an application password from your WordPress profile, not your account password."
        userField.isHidden = false; passwordField.isHidden = false; fallback.isHidden = true
        primary.title = "Verify connection"
    }
    private func busy(_ text: String) { note.stringValue = text; primary.isEnabled = false; fallback.isEnabled = false; siteField.isEnabled = false }
    private func failed(_ error: Error) {
        guard !closed else { return }
        note.stringValue = (error as? WordPressConnectionError)?.localizedDescription ?? "We couldn’t reach WordPress. Check the address and try again."
        primary.isEnabled = true; primary.title = verified != nil ? "Save destination" : (manual ? "Verify connection" : "Connect")
        fallback.isEnabled = true; siteField.isEnabled = true
    }
    @objc private func nextStep() {
        if let verified {
            do {
                let store = WordPressDestinationsStore.shared
                let destination = try store.save(discovery: verified.0, credential: verified.1, userID: verified.2)
                if PressShotDestinations.shouldAutoAssignPrimary { store.makePrimary(destination) }
                close()
            } catch { failed(error) }
            return
        }
        let address = siteField.stringValue
        let credential = WordPressCredential(username: userField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), password: passwordField.stringValue)
        busy("Finding WordPress at this address…")
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let discovery = try await client.discover(address)
                guard !closed else { return }
                if manual { await verify(discovery, credential: credential) }
                else { try startBrowser(discovery) }
            } catch { failed(error) }
        }
    }
    private func startBrowser(_ discovery: WordPressDiscovery) throws {
        let pending = WordPressApproval(discovery: discovery)
        let url = try pending.browserURL(); approval = pending
        busy("Approve PressShot in your browser, then return here. No password needs to be copied.")
        let auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "pressshot") { [weak self] callback, error in
            Task { @MainActor [weak self] in
                guard let self, !closed, let pending = approval else { return }
                approval = nil; authorization = nil
                guard error == nil, let callback else { failed(WordPressConnectionError.cancelled); return }
                do { let credential = try pending.credential(from: callback); await verify(pending.discovery, credential: credential) }
                catch { failed(error) }
            }
        }
        auth.presentationContextProvider = self; auth.prefersEphemeralWebBrowserSession = false
        authorization = auth
        if !auth.start() { approval = nil; authorization = nil; throw WordPressConnectionError.browserUnavailable }
    }
    private func verify(_ discovery: WordPressDiscovery, credential: WordPressCredential) async {
        busy("Checking the site and your upload permission. No capture is uploaded during setup…")
        do {
            let userID = try await client.verify(discovery, credential: credential)
            guard !closed else { return }
            verified = (discovery, credential, userID)
            heading.stringValue = "WordPress connection verified"
            note.stringValue = "\(discovery.title)\n\(discovery.siteURL.absoluteString)\n\nUploads allowed. This site uses direct file links, which follow the site's media-access rules. A PressShot library and revocable share pages aren't connected yet.\n\n" + (PressShotDestinations.shouldAutoAssignPrimary ? "Save makes this site your primary destination, so captures upload here." : "Save keeps your current primary choice. Check Primary in Upload destinations when you’re ready.")
            siteField.isHidden = true; userField.isHidden = true; passwordField.stringValue = ""; passwordField.isHidden = true; fallback.isHidden = true
            primary.title = "Save destination"; primary.isEnabled = true
        } catch { failed(error) }
    }
    @objc private func close() {
        guard !closed else { return }; closed = true
        approval = nil; verified = nil; passwordField.stringValue = ""
        task?.cancel(); authorization?.cancel(); authorization = nil
        parent.endSheet(panel); panel.orderOut(nil); onClose?()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { close(); return false }
}
