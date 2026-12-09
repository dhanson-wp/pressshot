import Cocoa
import XCTest

@MainActor
final class PressShotDeliveryTests: XCTestCase {
    private var directory: URL!
    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("pressshot-delivery-tests/" + UUID().uuidString)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }
    private func image() -> NSImage {
        ImageProbe.makeImage(width: 32, height: 24) { context in
            context.setFillColor(NSColor.systemBlue.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        }
    }
    func testCleanupDoesNotClaimMacShotOrOtherApplicationsFiles() {
        for name in ["macshot_upload_old.tmp", "macshot_mic_audio.m4a", "Recording yesterday.mp4", "pressshot-clipboard.png", "pressshot-clipboard-recording.mp4", UUID().uuidString + ".gif"] {
            XCTAssertFalse(LaunchCleanup.ownsTemporaryFilename(name), name)
        }
        XCTAssertTrue(LaunchCleanup.ownsTemporaryFilename("pressshot_upload_owned.tmp"))
    }
    func testPrimaryCannotBeDeselectedAndSecondaryIsCaptureScoped() {
        var selection = PressShotDestinationSelection(primaryID: "primary")
        selection.setSelected(false, id: "primary")
        selection.setSelected(true, id: "secondary")
        XCTAssertEqual(selection.selectedIDs, ["primary", "secondary"])
        XCTAssertEqual(PressShotDestinationSelection(primaryID: "primary").selectedIDs, ["primary"])
    }
    func testWithoutPrimaryTheFirstPickIsTheLinkSource() {
        var selection = PressShotDestinationSelection(primaryID: nil)
        XCTAssertNil(selection.linkID)
        selection.setSelected(true, id: "zeta"); selection.setSelected(true, id: "alpha")
        selection.setSelected(true, id: "zeta")
        XCTAssertEqual(selection.pickedIDs, ["zeta", "alpha"])
        XCTAssertEqual(selection.linkID, "zeta")
        selection.setSelected(false, id: "zeta")
        XCTAssertEqual(selection.linkID, "alpha")
        XCTAssertEqual(PressShotDestinationSelection(primaryID: "primary", additionalIDs: ["alpha"]).linkID, "primary")
    }
    func testWithoutPrimaryTheFirstPickCopiesItsLink() async throws {
        var pending: [String: PressShotDeliveryCenter.Completion] = [:], copied: [String] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, _, done in pending[provider] = done }, copyLink: { copied.append($0) })
        var selection = PressShotDestinationSelection(primaryID: nil)
        selection.setSelected(true, id: "zeta"); selection.setSelected(true, id: "alpha")
        let id = try XCTUnwrap(center.submit(image: image(), selection: selection))
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertEqual(center.record(id)?.primaryID, "zeta")
        pending["alpha"]?(.success("https://alpha.example/capture"))
        XCTAssertTrue(copied.isEmpty)
        pending["zeta"]?(.success("https://zeta.example/capture"))
        XCTAssertEqual(copied, ["https://zeta.example/capture"])
    }
    func testNothingPickedWithoutPrimaryKeepsTheCaptureLocal() async throws {
        var requested: [String] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, _, _ in requested.append(provider) }, copyLink: { _ in })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: nil)))
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertTrue(requested.isEmpty)
        XCTAssertEqual(center.record(id)?.message, "Saved on this Mac · no destination chosen")
    }
    func testTurningPrimaryOffIsRememberedUntilAPrimaryIsChosen() {
        let suite = TestDefaultsSuite.uniqueName("primary")
        let defaults = UserDefaults(suiteName: suite)!; defer { TestDefaultsSuite.remove(defaults, named: suite) }
        defaults.set("s3", forKey: "uploadProvider")
        PressShotDestinations.setPrimary(nil, defaults: defaults)
        XCTAssertNil(defaults.string(forKey: "uploadProvider"))
        XCTAssertTrue(defaults.bool(forKey: pressShotPrimaryOptOutKey))
        PressShotDestinations.setPrimary("s3", defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "uploadProvider"), "s3")
        XCTAssertFalse(defaults.bool(forKey: pressShotPrimaryOptOutKey))
    }
    func testSecondarySuccessNeverSubstitutesForPrimaryAndRetrySkipsCompleted() async throws {
        var pending: [String: PressShotDeliveryCenter.Completion] = [:]
        var requested: [String] = [], copied: [String] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, _, completion in
            requested.append(provider); pending[provider] = completion
        }, copyLink: { copied.append($0) })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary", additionalIDs: ["secondary"])))
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(center.fileURL(id)).path))
        pending["secondary"]?(.success("https://secondary.example/capture"))
        pending["primary"]?(.failure(URLError(.notConnectedToInternet)))
        XCTAssertTrue(copied.isEmpty)
        XCTAssertEqual(center.record(id)?.statuses["secondary"], .uploaded)
        center.retry(id)
        XCTAssertEqual(requested.filter { $0 == "secondary" }.count, 1)
        XCTAssertEqual(requested.filter { $0 == "primary" }.count, 2)
        pending["primary"]?(.success("https://primary.example/capture"))
        pending["primary"]?(.success("https://primary.example/duplicate-callback"))
        XCTAssertEqual(copied, ["https://primary.example/capture"])
        center.retry(id)
        XCTAssertEqual(requested.count, 3)
    }
    func testPrimaryNoteBecomesStatusAfterLinkIsCopied() async throws {
        var pending: [String: PressShotDeliveryCenter.Completion] = [:], copied: [String] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, _, done in pending[provider] = done }, copyLink: { copied.append($0) })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary")))
        await MediaExportCoordinator.shared.waitUntilIdle()
        pending["primary"]?(.success(.init(link: "https://primary.example/capture.png", note: "File link copied · not added to the Library")))
        XCTAssertEqual(copied, ["https://primary.example/capture.png"])
        XCTAssertEqual(center.record(id)?.statuses["primary"], .uploaded)
        XCTAssertEqual(center.record(id)?.message, "File link copied · not added to the Library")
        XCTAssertEqual(center.record(id)?.primaryNote, "File link copied · not added to the Library")
    }
    func testCopyPrimaryLinkAgainAfterUpload() async throws {
        var pending: [String: PressShotDeliveryCenter.Completion] = [:], copied: [String] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, _, done in pending[provider] = done }, copyLink: { copied.append($0) })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary")))
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertFalse(center.copyPrimaryLink(id))
        pending["primary"]?(.success("https://primary.example/capture"))
        XCTAssertTrue(center.copyPrimaryLink(id))
        XCTAssertEqual(copied, ["https://primary.example/capture", "https://primary.example/capture"])
        XCTAssertFalse(center.copyPrimaryLink(UUID().uuidString))
    }
    func testSecondaryNoteDoesNotReplacePrimaryStatus() async throws {
        var pending: [String: PressShotDeliveryCenter.Completion] = [:]
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, _, done in pending[provider] = done }, copyLink: { _ in })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary", additionalIDs: ["secondary"])))
        await MediaExportCoordinator.shared.waitUntilIdle()
        pending["primary"]?(.success("https://primary.example/capture"))
        pending["secondary"]?(.success(.init(link: "https://secondary.example/capture.png", note: "File link copied · not added to the Library")))
        XCTAssertEqual(center.record(id)?.message, "Link copied · local copy kept")
        XCTAssertNil(center.record(id)?.primaryNote)
    }
    func testPrimaryCopiesBeforeSecondaryCompletesAndAdditionalUploadKeepsLink() async throws {
        var pending: [String: PressShotDeliveryCenter.Completion] = [:], copied: [String] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, _, done in pending[provider] = done }, copyLink: { copied.append($0) })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary", additionalIDs: ["secondary"])))
        await MediaExportCoordinator.shared.waitUntilIdle()
        pending["primary"]?(.success("https://primary.example/capture"))
        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(center.record(id)?.isUploading, true)
        pending["secondary"]?(.success("https://secondary.example/capture"))
        center.addDestinations(["third", "primary"], to: id)
        XCTAssertEqual(center.record(id)?.statuses["primary"], .uploaded)
        XCTAssertEqual(center.record(id)?.statuses["third"], .uploading)
        pending["third"]?(.success("https://third.example/capture"))
        XCTAssertEqual(copied, ["https://primary.example/capture"])
    }
    func testInterruptedUploadRestoresLocalFileAndRetriesOnlyUnfinishedDestination() async throws {
        let first = PressShotDeliveryCenter(directory: directory, transport: { _, _, _ in }, copyLink: { _ in XCTFail("Unexpected clipboard write") })
        let id = try XCTUnwrap(first.submit(image: image(), selection: .init(primaryID: "primary", additionalIDs: ["secondary"])))
        await MediaExportCoordinator.shared.waitUntilIdle()
        first.associateHistory("synthetic-history", with: id)
        first.finish(id, destination: "secondary", result: .success("https://secondary.example/capture"))
        var requested: [String] = []
        let restored = PressShotDeliveryCenter(directory: directory, transport: { id, _, done in
            requested.append(id); done(.failure(URLError(.notConnectedToInternet)))
        }, copyLink: { _ in XCTFail("Unexpected clipboard write") })
        XCTAssertEqual(restored.record(id)?.historyEntryID, "synthetic-history")
        XCTAssertEqual(restored.record(id)?.statuses["primary"], .failed)
        XCTAssertEqual(restored.record(id)?.statuses["secondary"], .uploaded)
        restored.retry(id)
        XCTAssertEqual(requested, ["primary"])
        XCTAssertNotNil(NSImage(contentsOf: try XCTUnwrap(restored.fileURL(id))))
    }
    func testNoConnectionSavesLocallyWithoutTransportOrClipboard() async throws {
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, _, _ in XCTFail("Must not upload") }, copyLink: { _ in XCTFail("Must not copy") })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: nil)))
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertEqual(center.record(id)?.isUploading, false)
        XCTAssertNotNil(NSImage(contentsOf: try XCTUnwrap(center.fileURL(id))))
    }
    func testInvalidProviderLinkFailsWithoutChangingClipboard() async throws {
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, _, done in done(.success("file:///private/capture.png")) }, copyLink: { _ in XCTFail("Invalid link copied") })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary")))
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertEqual(center.record(id)?.statuses["primary"], .failed)
        XCTAssertNil(center.record(id)?.primaryLink)
    }
    func testFailedLocalSaveNeverStartsAnUpload() async throws {
        try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("synthetic obstruction".utf8).write(to: directory)
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, _, _ in XCTFail("Must not upload unsaved pixels") }, copyLink: { _ in XCTFail("Must not copy") })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary")))
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertEqual(center.record(id)?.isUploading, false)
        XCTAssertNil(center.record(id)?.primaryLink)
    }

    func testRecordingDestinationsMessageNamesCloudupOnlyWhenTheBuildHasIt() {
        XCTAssertEqual(PressShotDestinations.recordingDestinationsMessage(cloudupAvailable: false),
                       "Choose WordPress, Google Drive, or S3 as the primary destination for recordings.")
        XCTAssertEqual(PressShotDestinations.recordingDestinationsMessage(cloudupAvailable: true),
                       "Choose WordPress, Cloudup, Google Drive, or S3 as the primary destination for recordings.")
    }
    private func retinaImage() -> NSImage {
        let base = ImageProbe.makeImage(width: 64, height: 48) { context in
            context.setFillColor(NSColor.systemRed.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        }
        base.size = NSSize(width: 32, height: 24)
        return base
    }
    func testScreenshotPendingCopyUsesTheUploadFormat() async throws {
        var received: [URL] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, file, _ in received.append(file) }, copyLink: { _ in })
        var id: String?
        withDefaults(["imageFormat": "webp", "downscaleRetina": true]) {
            id = center.submit(image: retinaImage(), selection: .init(primaryID: "primary"))
        }
        await MediaExportCoordinator.shared.waitUntilIdle()
        let url = try XCTUnwrap(center.fileURL(try XCTUnwrap(id)))
        XCTAssertEqual(url.pathExtension, "webp")
        let bitmap = try XCTUnwrap(ImageProbe.bitmap(from: try XCTUnwrap(NSImage(contentsOf: url))))
        XCTAssertEqual(bitmap.pixelsWide, 32)
        XCTAssertEqual(bitmap.pixelsHigh, 24)
        XCTAssertEqual(received, [url])
    }
    func testHEICSettingStoresWebPForUpload() async throws {
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, _, _ in }, copyLink: { _ in })
        var id: String?
        withDefaults(["imageFormat": "heic"]) {
            id = center.submit(image: image(), selection: .init(primaryID: "primary"))
        }
        await MediaExportCoordinator.shared.waitUntilIdle()
        XCTAssertEqual(try XCTUnwrap(center.fileURL(try XCTUnwrap(id))).pathExtension, "webp")
    }
    func testTooTallForWebPStoresJPEGForUpload() async throws {
        var received: [URL] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, file, _ in received.append(file) }, copyLink: { _ in })
        var id: String?
        withDefaults(["imageFormat": "webp", "downscaleRetina": false]) {
            id = center.submit(image: ImageProbe.solidImage(width: 2, height: 16_384), selection: .init(primaryID: "primary"))
        }
        await MediaExportCoordinator.shared.waitUntilIdle()
        let url = try XCTUnwrap(center.fileURL(try XCTUnwrap(id)))
        XCTAssertEqual(url.pathExtension, "jpg")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.jpeg")
        XCTAssertEqual(received, [url])
    }
    func testRetryRefusesAnUnreadablePendingCapture() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        var webp: Data?
        withDefaults(["imageFormat": "webp"]) { webp = ImageEncoder.encode(ImageProbe.quadrantImage()) }
        let full = try XCTUnwrap(webp)
        try full.prefix(full.count / 2).write(to: directory.appendingPathComponent(id + ".webp"))
        let json = "{\"id\":\"\(id)\",\"fileExtension\":\"webp\",\"primaryID\":\"primary\",\"destinationIDs\":[\"primary\"],\"statuses\":{\"primary\":\"failed\"}}"
        try Data(json.utf8).write(to: directory.appendingPathComponent(id + ".json"))
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, _, _ in XCTFail("Must not upload unreadable bytes") }, copyLink: { _ in })
        center.retry(id)
        XCTAssertEqual(center.record(id)?.isUploading, false)
        XCTAssertEqual(center.record(id)?.message, "Couldn’t read the saved capture. Take it again.")
    }
    func testRetrySendsTheSameFile() async throws {
        var received: [URL] = []
        var pending: [String: PressShotDeliveryCenter.Completion] = [:]
        let center = PressShotDeliveryCenter(directory: directory, transport: { provider, file, done in received.append(file); pending[provider] = done }, copyLink: { _ in })
        let id = try XCTUnwrap(center.submit(image: image(), selection: .init(primaryID: "primary")))
        await MediaExportCoordinator.shared.waitUntilIdle()
        let url = try XCTUnwrap(center.fileURL(id))
        let before = try Data(contentsOf: url)
        pending["primary"]?(.failure(URLError(.notConnectedToInternet)))
        center.retry(id)
        XCTAssertEqual(received, [url, url])
        XCTAssertEqual(try Data(contentsOf: url), before)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
    func testOlderPNGPendingCaptureStillRetries() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let png = try XCTUnwrap(ImageEncoder.encodeWithCGImageDestination(cgImage: try XCTUnwrap(image().cgImage(forProposedRect: nil, context: nil, hints: nil)), type: "public.png", lossyQuality: nil))
        try png.write(to: directory.appendingPathComponent(id + ".png"))
        let json = "{\"id\":\"\(id)\",\"createdAt\":0,\"primaryID\":\"primary\",\"destinationIDs\":[\"primary\"],\"statuses\":{\"primary\":\"failed\"},\"links\":{},\"notes\":{},\"message\":\"x\"}"
        try Data(json.utf8).write(to: directory.appendingPathComponent(id + ".json"))
        var received: [URL] = []
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, file, _ in received.append(file) }, copyLink: { _ in })
        XCTAssertEqual(center.record(id)?.isRecording, false)
        center.retry(id)
        XCTAssertEqual(received.map(\.pathExtension), ["png"])
        XCTAssertEqual(received.first, center.fileURL(id))
    }
    func testUnknownPendingExtensionIsIgnored() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        try Data("x".utf8).write(to: directory.appendingPathComponent(id + ".heic"))
        let json = "{\"id\":\"\(id)\",\"fileExtension\":\"heic\",\"primaryID\":\"primary\",\"destinationIDs\":[\"primary\"]}"
        try Data(json.utf8).write(to: directory.appendingPathComponent(id + ".json"))
        let center = PressShotDeliveryCenter(directory: directory, transport: { _, _, _ in XCTFail("Must not upload") }, copyLink: { _ in })
        XCTAssertNil(center.record(id))
    }
}
