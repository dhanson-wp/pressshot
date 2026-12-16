import Cocoa
import XCTest

private final class WordPressFixtureProtocol: URLProtocol, @unchecked Sendable {
    nonisolated static let lock = NSLock()
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?
    nonisolated override class func canInit(with request: URLRequest) -> Bool { true }
    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    nonisolated override func stopLoading() {}
    nonisolated override func startLoading() {
        do {
            Self.lock.lock(); let handler = Self.handler; Self.lock.unlock()
            let (code, data) = try XCTUnwrap(handler)(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}

@MainActor
final class WordPressConnectionTests: XCTestCase {
    private let site = URL(string: "https://wordpress.example/subsite/")!
    private var discovery: WordPressDiscovery { .init(siteURL: site, apiURL: site.appendingPathComponent("wp-json/"), title: "Synthetic site", authorizationURL: site.appendingPathComponent("wp-admin/authorize-application.php")) }
    private let credential = WordPressCredential(username: "synthetic", password: "synthetic-application-password")
    private func client(_ handler: @escaping (URLRequest) throws -> (Int, Data)) -> WordPressClient {
        WordPressFixtureProtocol.lock.lock(); WordPressFixtureProtocol.handler = handler; WordPressFixtureProtocol.lock.unlock()
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [WordPressFixtureProtocol.self]
        return WordPressClient(configuration: configuration)
    }
    private func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    private func callback(_ approval: WordPressApproval, site: String? = nil) -> URL {
        var c = URLComponents(url: approval.callbackURL, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "site_url", value: site ?? self.site.absoluteString), .init(name: "user_login", value: credential.username), .init(name: "password", value: credential.password)]
        return c.url!
    }
    func testAddressRulesPermitOnlyHTTPSAndExplicitLoopbackHTTP() throws {
        XCTAssertEqual(try WordPressURLRules.site("wordpress.example/blog").absoluteString, "https://wordpress.example/blog/")
        XCTAssertNoThrow(try WordPressURLRules.site("http://localhost:8930"))
        for bad in ["http://wordpress.example", "https://user:password@wordpress.example", "https://wordpress.example/?token=x", "https://wordpress.example/#fragment", "file:///tmp/wordpress", "http://127.0.0.1.example"] { XCTAssertThrowsError(try WordPressURLRules.site(bad), bad) }
    }
    func testCallbackRequiresPendingNonceMatchingSiteAndLifetime() throws {
        let pending = WordPressApproval(discovery: discovery)
        XCTAssertEqual(try pending.credential(from: callback(pending)).username, credential.username)
        XCTAssertThrowsError(try pending.credential(from: callback(pending, site: "https://other.example/")))
        XCTAssertThrowsError(try pending.credential(from: callback(pending), now: Date().addingTimeInterval(601)))
        XCTAssertThrowsError(try pending.credential(from: callback(pending).deletingLastPathComponent()))
        XCTAssertThrowsError(try pending.credential(from: URL(string: callback(pending).absoluteString + "&password=other")!))
    }
    func testApproveAddressIsShortUniqueAndNamesThisMac() throws {
        let a = WordPressApproval(discovery: discovery), b = WordPressApproval(discovery: discovery)
        XCTAssertNotEqual(a.nonce, b.nonce)
        XCTAssertEqual(a.nonce.count, 16)
        XCTAssertTrue(a.nonce.allSatisfy { "abcdefghjkmnpqrstuvwxyz23456789".contains($0) })
        XCTAssertEqual(a.callbackURL.absoluteString, "pressshot://connect/" + a.nonce)
        let browser = try XCTUnwrap(URLComponents(url: a.browserURL(), resolvingAgainstBaseURL: false))
        let name = try XCTUnwrap(browser.queryItems?.first(where: { $0.name == "app_name" })?.value)
        XCTAssertTrue(name.hasPrefix("PressShot on "))
        XCTAssertLessThanOrEqual(name.count, 73)
    }
    func testWordPressDoubleEncodingAndBrowserCancellation() throws {
        let pending = WordPressApproval(discovery: discovery)
        var c = URLComponents(url: pending.callbackURL, resolvingAgainstBaseURL: false)!
        c.queryItems = [.init(name: "site_url", value: "https%3A%2F%2Fwordpress.example%2Fsubsite%2F"), .init(name: "user_login", value: "user%40example.test"), .init(name: "password", value: "abcd%20efgh")]
        XCTAssertEqual(try pending.credential(from: c.url!).username, "user@example.test")
        XCTAssertEqual(try pending.credential(from: c.url!).password, "abcd efgh")
        c.queryItems = [.init(name: "success", value: "false")]
        XCTAssertThrowsError(try pending.credential(from: c.url!))
        let browser = try XCTUnwrap(URLComponents(url: pending.browserURL(), resolvingAgainstBaseURL: false))
        XCTAssertEqual(browser.queryItems?.first(where: { $0.name == "success_url" })?.value, pending.callbackURL.absoluteString)
    }
    func testDiscoveryDoesNotSendCredentialsAndRejectsForeignAuthorization() async throws {
        let site = self.site
        let body = try json(["url": site.absoluteString, "name": "Synthetic", "namespaces": ["wp/v2"], "routes": ["/wp/v2/media": [:]], "authentication": ["application-passwords": ["endpoints": ["authorization": "https://foreign.example/authorize"]]]])
        let result = try await client { req in
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization")); XCTAssertFalse(req.httpShouldHandleCookies)
            return (200, body)
        }.discover(site.absoluteString)
        XCTAssertNil(result.authorizationURL)
        XCTAssertEqual(result.apiURL, site.appendingPathComponent("wp-json/"))
    }
    func testPlainPermalinkDiscoveryAndVerificationPreserveRestRoute() async throws {
        let site = self.site
        let index = try json(["url": site.absoluteString, "namespaces": ["wp/v2"], "routes": ["/wp/v2/media": [:]]])
        let user = try json(["id": 7, "capabilities": ["upload_files": true]])
        let client = client { req in
            let c = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
            if req.url!.path.contains("wp-json") { return (404, Data("{}".utf8)) }
            if c.queryItems?.contains(where: { $0.value == "/wp/v2/users/me" }) == true {
                XCTAssertNotNil(req.value(forHTTPHeaderField: "Authorization"))
                XCTAssertTrue(c.queryItems?.contains(where: { $0.name == "context" && $0.value == "edit" }) == true)
                XCTAssertEqual(c.queryItems?.first(where: { $0.name == "_fields" })?.value, "id,capabilities")
                return (200, user)
            }
            return (200, index)
        }
        let discovered = try await client.discover(site.absoluteString)
        let verifiedID = try await client.verify(discovered, credential: credential)
        XCTAssertEqual(verifiedID, 7)
    }
    func testPrivateSiteFallsBackToStandardApprovalOnTheSameSite() async throws {
        let site = self.site
        let privateSite = try json(["code": "private_site", "message": "This site is private.", "data": ["status": 403]])
        let result = try await client { req in
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
            return (403, privateSite)
        }.discover(site.absoluteString)
        XCTAssertEqual(result.siteURL, site)
        XCTAssertEqual(result.apiURL, site.appendingPathComponent("wp-json/"))
        XCTAssertEqual(result.authorizationURL, site.appendingPathComponent("wp-admin/authorize-application.php"))
        let browser = try XCTUnwrap(URLComponents(url: WordPressApproval(discovery: result).browserURL(), resolvingAgainstBaseURL: false))
        XCTAssertEqual(browser.host, site.host)
    }
    func testUnrecognizedForbiddenResponseIsNotTreatedAsWordPress() async throws {
        for body in [Data("<html>Forbidden</html>".utf8), try json(["code": "something_else"])] {
            do { _ = try await client { _ in (403, body) }.discover(site.absoluteString); XCTFail("Non-WordPress 403 accepted") }
            catch { XCTAssertEqual(error as? WordPressConnectionError, .discovery) }
        }
    }
    func testNoUploadCapabilityOrRejectedPasswordFailsVerification() async throws {
        for (code, body) in [(200, try json(["id": 3, "capabilities": ["upload_files": false]])), (401, Data("{}".utf8)), (403, Data("{}".utf8))] {
            do { _ = try await client { _ in (code, body) }.verify(discovery, credential: credential); XCTFail("Unverified account accepted") } catch { XCTAssertTrue(error is WordPressConnectionError) }
        }
    }
    func testUploadSendsWebPFileWithMatchingTypeAndName() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".webp")
        try Data([82,73,70,70]).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let response = try json(["id": 25, "source_url": "https://wordpress.example/subsite/synthetic.webp"])
        var seen = false
        let client = client { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "image/webp")
            let disposition = request.value(forHTTPHeaderField: "Content-Disposition") ?? ""
            XCTAssertTrue(disposition.contains("filename=\"PressShot-") && disposition.hasSuffix(".webp\""))
            seen = true
            return (201, response)
        }
        _ = try await client.upload(file: file, mime: "image/webp", discovery: discovery, credential: credential)
        XCTAssertTrue(seen)
        do { _ = try await client.upload(file: file, mime: "image/heic", discovery: discovery, credential: credential); XCTFail("HEIC accepted") } catch { XCTAssertTrue(error is WordPressConnectionError) }
    }
    func testUploadSendsFileBodyAndRejectsInvalidReturnedLink() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data([137,80,78,71]).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let response = try json(["id": 22, "source_url": "javascript:alert(1)"])
        let client = client { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "image/png")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Disposition")?.hasSuffix(".png\"") == true)
            return (201, response)
        }
        do { _ = try await client.upload(file: file, mime: "image/png", discovery: discovery, credential: credential); XCTFail("Invalid link accepted") } catch { XCTAssertTrue(error is WordPressConnectionError) }
    }
    private func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
        return data
    }
    private let shareResponse = #"{"id":22,"source":"pressshot","shareUrl":"https://wordpress.example/s/Ab3d"}"#
    func testRegisterSendsSourceWithSameCredentialAndReturnsShareLink() async throws {
        var requests = 0
        let api = client { request in
            requests += 1
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/subsite/wp-json/pressshot/v1/captures/22/register")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("synthetic:synthetic-application-password".utf8).base64EncodedString())
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.timeoutInterval, WordPressClient.registerTimeout)
            XCTAssertEqual(WordPressClient.registerTimeout, 15)
            XCTAssertEqual(try JSONSerialization.jsonObject(with: self.body(request)) as? [String: String], ["source": "pressshot"])
            return (200, Data(self.shareResponse.utf8))
        }
        let result = await api.register(mediaID: 22, discovery: discovery, credential: credential)
        XCTAssertEqual(result, .shared(URL(string: "https://wordpress.example/s/Ab3d")!))
        XCTAssertEqual(requests, 1)
    }
    func testRegisterKeepsRestRouteOnPlainPermalinkSites() async throws {
        let plain = WordPressDiscovery(siteURL: site, apiURL: URL(string: "https://wordpress.example/subsite/?rest_route=/")!, title: "Synthetic", authorizationURL: nil)
        let api = client { request in
            let c = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            XCTAssertEqual(c.queryItems?.first(where: { $0.name == "rest_route" })?.value, "/pressshot/v1/captures/22/register")
            return (200, Data(self.shareResponse.utf8))
        }
        let result = await api.register(mediaID: 22, discovery: plain, credential: credential)
        XCTAssertEqual(result, .shared(URL(string: "https://wordpress.example/s/Ab3d")!))
    }
    func testRegisterWithoutPluginIsQuiet() async throws {
        for answer in [Data(#"{"code":"rest_no_route"}"#.utf8), Data()] {
            var requests = 0
            let result = await client { _ in requests += 1; return (404, answer) }.register(mediaID: 22, discovery: discovery, credential: credential)
            XCTAssertEqual(result, .noPlugin); XCTAssertEqual(requests, 1)
        }
    }
    func testRegisterRefusesForeignOrMissingShareLink() async throws {
        for answer in [#"{"id":22,"shareUrl":"https://other.example/s/x"}"#, #"{"id":22,"shareUrl":"javascript:alert(1)"}"#, #"{"id":22}"#] {
            let result = await client { _ in (200, Data(answer.utf8)) }.register(mediaID: 22, discovery: discovery, credential: credential)
            XCTAssertEqual(result, .failed, answer)
        }
    }
    func testRegisterPluginErrorsFailWithoutRetry() async throws {
        for (code, name) in [(400, "pressshot_unknown_source"), (403, "pressshot_forbidden"), (404, "pressshot_not_found")] {
            var requests = 0
            let result = await client { _ in requests += 1; return (code, Data(#"{"code":"\#(name)"}"#.utf8)) }.register(mediaID: 22, discovery: discovery, credential: credential)
            XCTAssertEqual(result, .failed, name); XCTAssertEqual(requests, 1, name)
        }
    }
    func testRegisterRetriesOnceAfterNetworkOrServerError() async throws {
        var requests = 0
        let recovered = await client { _ in
            requests += 1
            if requests == 1 { throw URLError(.timedOut) }
            return (200, Data(self.shareResponse.utf8))
        }.register(mediaID: 22, discovery: discovery, credential: credential)
        XCTAssertEqual(recovered, .shared(URL(string: "https://wordpress.example/s/Ab3d")!)); XCTAssertEqual(requests, 2)
        requests = 0
        let failed = await client { _ in requests += 1; return (500, Data("{}".utf8)) }.register(mediaID: 22, discovery: discovery, credential: credential)
        XCTAssertEqual(failed, .failed); XCTAssertEqual(requests, 2)
    }
    private final class MemoryCredentials: WordPressCredentialStore {
        var values: [String: WordPressCredential] = [:]
        var failWrites = false
        func read(_ id: String) throws -> WordPressCredential { try XCTUnwrap(values[id]) }
        func write(_ credential: WordPressCredential, id: String) throws { if failWrites { throw WordPressConnectionError.keychain }; values[id] = credential }
        func remove(_ id: String) throws { values[id] = nil }
    }
    func testSavingUsesCredentialStoreAndDoesNotChangePrimary() throws {
        let suite = TestDefaultsSuite.uniqueName("wordpress")
        let defaults = UserDefaults(suiteName: suite)!; defer { TestDefaultsSuite.remove(defaults, named: suite) }
        defaults.set("s3", forKey: "uploadProvider")
        let credentials = MemoryCredentials(), store = WordPressDestinationsStore(defaults: defaults, credentials: credentials)
        let saved = try store.save(discovery: discovery, credential: credential, userID: 3)
        XCTAssertEqual(defaults.string(forKey: "uploadProvider"), "s3")
        XCTAssertFalse(String(data: try XCTUnwrap(defaults.data(forKey: "pressshotWordPressDestinations")), encoding: .utf8)!.contains(credential.password))
        XCTAssertEqual(try credentials.read(saved.id).password, credential.password)
        store.makePrimary(saved); XCTAssertEqual(defaults.string(forKey: "uploadProvider"), saved.providerID)
        let reloaded = WordPressDestinationsStore(defaults: defaults, credentials: credentials)
        XCTAssertEqual(reloaded.destinations, [saved])
        try store.remove(saved); XCTAssertNil(defaults.string(forKey: "uploadProvider")); XCTAssertTrue(credentials.values.isEmpty)
    }
    func testConnectionsAreExcludedFromSettingsBackups() {
        XCTAssertFalse(SettingsPortability.isPortable("pressshotWordPressDestinations"))
    }
    func testFailedKeychainWriteDoesNotSaveDestination() throws {
        let suite = TestDefaultsSuite.uniqueName("wordpress")
        let defaults = UserDefaults(suiteName: suite)!; defer { TestDefaultsSuite.remove(defaults, named: suite) }
        let credentials = MemoryCredentials(); credentials.failWrites = true
        let store = WordPressDestinationsStore(defaults: defaults, credentials: credentials)
        XCTAssertThrowsError(try store.save(discovery: discovery, credential: credential, userID: 3))
        XCTAssertTrue(store.destinations.isEmpty); XCTAssertNil(defaults.data(forKey: "pressshotWordPressDestinations"))
    }
    func testRecordingUploadUsesTheSavedPrimaryCredentialAndMP4Mime() async throws {
        let suite = TestDefaultsSuite.uniqueName("wordpress-recording")
        let defaults = UserDefaults(suiteName: suite)!; defer { TestDefaultsSuite.remove(defaults, named: suite) }
        let response = try json(["id": 23, "source_url": "https://wordpress.example/subsite/synthetic.mp4"])
        var requests = 0
        let api = client { request in
            requests += 1
            if request.url?.path == "/subsite/wp-json/pressshot/v1/captures/23/register" { return (200, Data(#"{"id":23,"shareUrl":"https://wordpress.example/s/Rec1"}"#.utf8)) }
            if request.url?.path == "/subsite/wp-json/wpcom/v2/videopress/upload-jwt" { return (404, Data(#"{"code":"rest_no_route"}"#.utf8)) }
            XCTAssertEqual(request.url?.path, "/subsite/wp-json/wp/v2/media")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "video/mp4")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Basic " + Data("synthetic:synthetic-application-password".utf8).base64EncodedString())
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Disposition")?.hasSuffix(".mp4\"") == true)
            return (201, response)
        }
        let store = WordPressDestinationsStore(defaults: defaults, credentials: MemoryCredentials(), client: api)
        let destination = try store.save(discovery: discovery, credential: credential, userID: 3)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        try Data("synthetic video".utf8).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let link = try await store.uploadRecording(provider: destination.providerID, file: file)
        XCTAssertEqual(link, PressShotDeliveryCenter.Delivered(link: "https://wordpress.example/s/Rec1"))
        XCTAssertEqual(requests, BuildVariant.isOffline ? 2 : 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        do { _ = try await store.uploadRecording(provider: "wordpress:missing", file: file); XCTFail("Missing destination accepted") }
        catch { XCTAssertTrue(error is WordPressConnectionError) }
        XCTAssertEqual(requests, BuildVariant.isOffline ? 2 : 3)
    }

    func testGIFRecordingUploadsAsAnImageAndJoinsTheLibrary() async throws {
        let suite = TestDefaultsSuite.uniqueName("wordpress-gif")
        let defaults = UserDefaults(suiteName: suite)!; defer { TestDefaultsSuite.remove(defaults, named: suite) }
        let response = try json(["id": 24, "source_url": "https://wordpress.example/subsite/synthetic.gif"])
        var paths: [String] = []
        let api = client { request in
            paths.append(request.url?.path ?? "")
            if request.url?.path == "/subsite/wp-json/pressshot/v1/captures/24/register" { return (200, Data(#"{"id":24,"shareUrl":"https://wordpress.example/s/Gif1"}"#.utf8)) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "image/gif")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Disposition")?.hasSuffix(".gif\"") == true)
            return (201, response)
        }
        let store = WordPressDestinationsStore(defaults: defaults, credentials: MemoryCredentials(), client: api)
        let destination = try store.save(discovery: discovery, credential: credential, userID: 3)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        try Data("GIF89a synthetic".utf8).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let delivered = try await store.uploadRecording(provider: destination.providerID, file: file)
        XCTAssertEqual(delivered, PressShotDeliveryCenter.Delivered(link: "https://wordpress.example/s/Gif1"))
        // A GIF is an image: it goes straight to Media and never asks for a VideoPress upload pass.
        XCTAssertEqual(paths, ["/subsite/wp-json/wp/v2/media", "/subsite/wp-json/pressshot/v1/captures/24/register"])
    }

    private func uploadImage(registerStatus: Int, registerBody: String) async throws -> PressShotDeliveryCenter.Delivered {
        let suite = TestDefaultsSuite.uniqueName("wordpress-image")
        let defaults = UserDefaults(suiteName: suite)!; defer { TestDefaultsSuite.remove(defaults, named: suite) }
        let media = try json(["id": 24, "source_url": "https://wordpress.example/subsite/synthetic.png"])
        let api = client { request in
            request.url?.path.hasSuffix("/register") == true ? (registerStatus, Data(registerBody.utf8)) : (201, media)
        }
        let store = WordPressDestinationsStore(defaults: defaults, credentials: MemoryCredentials(), client: api)
        let destination = try store.save(discovery: discovery, credential: credential, userID: 3)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data([137,80,78,71]).write(to: file); defer { try? FileManager.default.removeItem(at: file) }
        let result = await withCheckedContinuation { continuation in
            store.uploadImage(provider: destination.providerID, file: file) { continuation.resume(returning: $0) }
        }
        return try result.get()
    }
    func testImageUploadFallsBackToFileLinkWithNoteWhenRegisterFails() async throws {
        let delivered = try await uploadImage(registerStatus: 403, registerBody: #"{"code":"pressshot_forbidden"}"#)
        XCTAssertEqual(delivered, .init(link: "https://wordpress.example/subsite/synthetic.png", note: "File link copied · not added to the Library"))
        XCTAssertEqual(WordPressDestinationsStore.libraryNote, "File link copied · not added to the Library")
    }
    func testImageUploadWithoutPluginCopiesFileLinkQuietly() async throws {
        let delivered = try await uploadImage(registerStatus: 404, registerBody: #"{"code":"rest_no_route"}"#)
        XCTAssertEqual(delivered, .init(link: "https://wordpress.example/subsite/synthetic.png"))
        XCTAssertNil(delivered.note)
    }
}
