import CryptoKit
import Foundation
import Testing
@testable import AutoSign

private let repository = "https://github.com/owner/Demo"

@Test func gitHubSourceRecognizesOnlyRepositoryAndReleaseURLs() throws {
    for suffix in ["", "/", ".git", "/releases", "/releases/latest/", "?tab=readme-ov-file#intro"] {
        #expect(try AppSourceService.sourceURL(from: repository + suffix).absoluteString == repository)
    }
    let tag = try AppSourceService.sourceURL(from: repository + "/releases/tag/beta/v2")
    #expect(GitHubReleaseSource(tag)?.tag == "beta/v2")
    #expect(try AppSourceService.sourceURL(from: tag.absoluteString) == tag)
    for input in ["https://github.com.example.org/owner/Demo", "https://github.com:8000/owner/Demo",
                  "https://raw.githubusercontent.com/owner/Demo/main/apps.json",
                  repository + "/blob/main/apps.json", repository + "/releases/download/v1/apps.json"] {
        let url = try AppSourceService.sourceURL(from: input)
        #expect(GitHubReleaseSource(url) == nil)
        #expect(url.absoluteString == input)
    }
}

private final class GitHubFixture: URLProtocol, @unchecked Sendable {
    static let archive = Result<Data, Error> {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appending(path: "Payload/App.app")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleDisplayName": "Fixture", "CFBundleIdentifier": "org.example.fixture",
            "CFBundleShortVersionString": "2.7", "CFBundleVersion": "11", "MinimumOSVersion": "16.0"
        ], format: .binary, options: 0)
        try plist.write(to: folder.appending(path: "Info.plist"))
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/zip")
        process.currentDirectoryURL = base
        process.arguments = ["-q", "app.ipa", "Payload/App.app/Info.plist"]
        try process.run()
        process.waitUntilExit()
        return try Data(contentsOf: base.appending(path: "app.ipa"))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let ipa = try? Self.archive.get() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        func send(_ body: Data, status: Int = 200, headers: [String: String] = [:]) {
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        let sha = SHA256.hash(data: ipa).map { String(format: "%02x", $0) }.joined()
        if url.host == "api.github.com" {
            let tag = url.lastPathComponent == "latest" ? "v9" : url.lastPathComponent
            if tag == "limited" {
                send(Data(), status: 403, headers: ["X-RateLimit-Remaining": "0"])
                return
            }
            guard url.path == "/repos/owner/Demo/releases/latest" || url.path == "/repos/owner/Demo/releases/tags/\(tag)"
            else { send(Data(), status: 404); return }
            let host = tag == "external" ? "https://example.com" : repository
            let asset = """
            {"browser_download_url":"\(host)/releases/download/\(tag)/Demo.IPA","size":\(ipa.count),"digest":"sha256:\(sha)"}
            """
            let assets = tag == "none" ? "" : tag == "duplicate" ? ",\(asset),\(asset)" : ",\(asset)"
            let body = """
            {"tag_name":"\(tag)","body":"Release notes","published_at":"2026-01-02T00:00:00Z",
             "draft":false,"prerelease":false,"assets":[{"browser_download_url":"\(repository)/other.dmg"}\(assets)]}
            """
            send(Data(body.utf8))
        } else if url.path.hasSuffix("/releases/tag/limited") {
            let html = """
            <html><head></head><body><relative-time datetime="2026-01-02T00:00:00Z"></relative-time>
            <div data-test-selector="body-content">修复</div></body></html>
            """
            send(Data(html.utf8))
        } else if url.path.hasSuffix("/releases/expanded_assets/limited") {
            let html = """
            <ul><li><a href="/owner/Demo/releases/download/limited/Demo.IPA">Demo</a><span>sha256:\(sha)</span></li></ul>
            """
            send(Data(html.utf8))
        } else if url.pathExtension == "IPA" {
            if request.httpMethod == "HEAD" {
                send(Data(), headers: ["Content-Length": String(ipa.count)])
            } else if url.path.contains("/bad/") {
                send(Data(repeating: 0, count: ipa.count))
            } else if let range = request.value(forHTTPHeaderField: "Range") {
                let bounds = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
                guard bounds.count == 2, bounds[0] <= bounds[1], bounds[1] < ipa.count else { send(Data(), status: 416); return }
                let span = "\(bounds[0])-\(bounds[1])/\(ipa.count)"
                send(ipa.subdata(in: bounds[0]..<(bounds[1] + 1)), status: 206, headers: ["Content-Range": "bytes \(span)"])
            } else { send(ipa) }
        } else { send(Data(), status: 404) }
    }
}

private func gitHubSession() throws -> URLSession {
    // Build the fixture before URLProtocol starts running on CFNetwork's run loop.
    _ = try GitHubFixture.archive.get()
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [GitHubFixture.self]
    return URLSession(configuration: config)
}

@Test @MainActor func gitHubSourceReadsActualIdentityPersistsAndRefreshes() async throws {
    let suite = "AutoSignTests.GitHub.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let session = try gitHubSession()
    defer { session.invalidateAndCancel() }
    let service = AppSourceService(session: session)
    let library = SourceLibraryModel(preferences: defaults, service: service)
    await library.addSource(repository)
    #expect(library.errorMessage == nil)
    let app = try #require(library.selectedSource?.catalog.apps.first)
    let version = try #require(app.latestVersion)
    #expect(app.name == "Fixture")
    #expect(app.id == "org.example.fixture")
    #expect(version.displayVersion == "2.7 (11)")
    #expect(version.minOSVersion == "16.0")
    #expect(version.downloadURL.lastPathComponent == "Demo.IPA")
    #expect(version.localizedDescription == "Release notes")
    #expect(version.gitHubDigest != nil)
    await library.addSource(repository + "/releases/latest")
    #expect(library.sources.count == 1)
    #expect(library.errorMessage != nil)
    await library.refreshSources()
    #expect(library.sourceErrors.isEmpty)
    let pinned = try await library.fetchAndSaveSource(repository + "/releases/tag/limited")
    #expect(pinned.catalog.apps.first?.latestVersion?.localizedDescription == "修复")
    #expect(pinned.catalog.apps.first?.latestVersion?.gitHubDigest == version.gitHubDigest)
    #expect(AppSourceStore.load(from: defaults).count == 2)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = try await service.download(version, to: directory)
    #expect(try await AppSourceService.packageBundleIdentifier(at: file) == app.id)
    var wrongDigest = version
    wrongDigest.gitHubDigest = "sha256:" + String(repeating: "0", count: 64)
    await #expect(throws: AppSourceError.self) { try await service.download(wrongDigest, to: directory) }
}

@Test(arguments: ["none", "external", "duplicate", "bad"])
func gitHubSourceRejectsUnusableReleases(tag: String) async throws {
    let session = try gitHubSession()
    defer { session.invalidateAndCancel() }
    let url = try AppSourceService.sourceURL(from: repository + "/releases/tag/" + tag)
    await #expect(throws: AppSourceError.self) { try await AppSourceService(session: session).fetchCatalog(at: url) }
}

@Test @MainActor func liveGitHubSourceWhenConfigured() async throws {
    guard let url = ProcessInfo.processInfo.environment["AUTOSIGN_GITHUB_INTEGRATION_URL"] else { return }
    let suite = "AutoSignTests.GitHubLive.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let library = SourceLibraryModel(preferences: defaults)
    await library.addSource(url)
    #expect(library.errorMessage == nil)
    let source = try #require(library.selectedSource)
    let app = try #require(source.catalog.apps.first)
    let version = try #require(app.latestVersion)
    print(source.id, app.name, app.id, version.displayVersion, version.minOSVersion ?? "-", version.size ?? 0,
          "icon bytes", app.iconPNG?.count ?? 0, "notes", version.localizedDescription?.prefix(24) ?? "-",
          "has digest", version.gitHubDigest != nil)
    let refreshed = try await library.fetchAndSaveSource(url)
    #expect(refreshed.catalog.apps.first?.id == app.id)
    #expect(library.sources.count == 1)
}
