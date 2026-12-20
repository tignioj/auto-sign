import AutoSignLocalization
import Foundation

/// A repository (latest public release) or a pinned release. Keep the subscription
/// URL separate from both the API endpoint and the expiring CDN download URL.
struct GitHubReleaseSource: Sendable {
    let owner: String
    let repository: String
    let tag: String?

    init?(_ url: URL) {
        guard url.scheme == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let parts = url.path(percentEncoded: false).split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0].wholeMatch(of: /[a-zA-Z0-9-]+/) != nil,
              parts[1].wholeMatch(of: /[a-zA-Z0-9_.-]+/) != nil else { return nil }
        owner = parts[0]
        repository = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        guard !["", ".", ".."].contains(repository) else { return nil }
        let suffix = Array(parts.dropFirst(2))
        if suffix.isEmpty || suffix == ["releases"] || suffix == ["releases", "latest"] {
            tag = nil
        } else if suffix.count >= 3, suffix.starts(with: ["releases", "tag"]),
                  suffix.dropFirst(2).allSatisfy({ $0 != "." && $0 != ".." }) {
            tag = suffix.dropFirst(2).joined(separator: "/")
        } else { return nil }
    }

    private var root: URL { URL(string: "https://github.com/\(owner)/\(repository)")! }
    var subscriptionURL: URL {
        tag.map { root.appending(path: "releases/tag").appending(component: $0) } ?? root
    }

    private struct Release: Decodable {
        let tagName: String
        let publishedAt: String?
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    private struct Asset: Decodable {
        let browserDownloadUrl: URL
        let size: Int64?
        let digest: String?
    }

    private var unavailable: AppSourceError {
        .invalid(L10n.tr("未找到公开的 GitHub Release，请检查仓库地址或版本标签。"))
    }

    private func release(using session: URLSession) async throws -> Release {
        let endpoint = URL(string: "https://api.github.com/repos/\(owner)/\(repository)/releases")!
        let url = tag.map { endpoint.appending(path: "tags").appending(component: $0) } ?? endpoint.appending(path: "latest")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("AutoSign", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 404 { throw unavailable }
            if http.statusCode == 429 || (http.statusCode == 403 && http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0") {
                return try await publicRelease(using: session)
            }
        }
        try AppSourceService.validateResponse(response)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let release = try? decoder.decode(Release.self, from: data),
              !release.draft, !release.tagName.isEmpty,
              tag.map({ $0 == release.tagName }) ?? !release.prerelease else { throw unavailable }
        return release
    }

    // The public release page remains available when the anonymous API quota
    // runs out. Only read links from GitHub's asset list, never from release notes.
    private func publicRelease(using session: URLSession) async throws -> Release {
        func page(_ url: URL) async throws -> (URL, String, XMLDocument) {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            let (data, response) = try await session.data(for: request)
            try AppSourceService.validateResponse(response)
            guard let final = response.url, final.scheme == "https", final.host == "github.com",
                  let html = String(data: data, encoding: .utf8) else { throw unavailable }
            // libxml's HTML reader otherwise assumes Latin-1 for GitHub's UTF-8 pages.
            let text = html.replacingOccurrences(of: "<head>", with: #"<head><meta http-equiv="Content-Type" content="text/html; charset=utf-8">"#)
            let document = try XMLDocument(xmlString: text, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
            return (final, html, document)
        }

        let url = tag == nil ? root.appending(path: "releases/latest") : subscriptionURL
        let (final, html, document) = try await page(url)
        guard let resolved = Self(final), resolved.root.path.lowercased() == root.path.lowercased(),
              let version = resolved.tag, tag == nil || tag == version else { throw unavailable }
        let notes = try document.nodes(forXPath: "//*[@data-test-selector='body-content']").first?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let date = html.firstMatch(of: #/<relative-time\b[^>]*datetime="([^"]+)"/#).map { String($0.1) }
        let listURL = root.appending(path: "releases/expanded_assets").appending(component: version)
        let (_, _, list) = try await page(listURL)
        let assets = try list.nodes(forXPath: "//li").compactMap { row -> Asset? in
            guard let href = try row.nodes(forXPath: ".//a/@href").first?.stringValue,
                  let link = URL(string: href, relativeTo: root)?.absoluteURL else { return nil }
            let hash = row.stringValue?.firstMatch(of: /sha256:[0-9a-f]{64}/).map { String($0.0) }
            return Asset(browserDownloadUrl: link, size: nil, digest: hash)
        }
        return Release(tagName: version, publishedAt: date, body: notes, draft: false, prerelease: false, assets: assets)
    }

    func catalog(using session: URLSession, cached: AppSourceCatalog?) async throws -> AppSourceCatalog {
        let release = try await release(using: session)
        var apps: [SourceApp] = []
        for asset in release.assets {
            let url = asset.browserDownloadUrl
            guard url.pathExtension.lowercased() == "ipa" else { continue }
            // Don't follow an arbitrary download URL supplied by an HTML fragment.
            let path = url.path(percentEncoded: false).split(separator: "/").map(String.init)
            guard url.scheme == "https", url.host == "github.com", url.user == nil, url.password == nil,
                  url.port == nil, url.query == nil, url.fragment == nil, path.count >= 6,
                  path[0].lowercased() == owner.lowercased(), path[1].lowercased() == repository.lowercased(),
                  path[2...3] == ["releases", "download"], !path.contains(".."), !path.contains("."),
                  path[4...].dropLast().joined(separator: "/") == release.tagName else { throw unavailable }
            try Task.checkCancellation()
            let digest = asset.digest?.wholeMatch(of: /sha256:[0-9a-f]{64}/).map { String($0.0) }
            let info: ReleaseIPA.Metadata
            if let digest, let app = cached?.apps.first(where: { $0.latestVersion?.downloadURL == url }),
               let old = app.latestVersion, let size = old.size, old.gitHubDigest == digest,
               asset.size == nil || asset.size == size {
                info = .init(name: app.name, bundleIdentifier: app.id, version: old.version, build: old.buildVersion,
                             minimumOS: old.minOSVersion, icon: app.iconPNG, size: size)
            } else {
                info = try await ReleaseIPA.inspect(url, size: asset.size, session: session)
            }
            guard !apps.contains(where: { $0.id == info.bundleIdentifier }) else {
                throw AppSourceError.invalid(L10n.tr("这个 GitHub Release 含有多个应用标识相同的 IPA，无法自动选择。"))
            }
            let version = SourceAppVersion(version: info.version, buildVersion: info.build, date: release.publishedAt,
                localizedDescription: release.body, downloadURL: url, size: info.size, minOSVersion: info.minimumOS,
                maxOSVersion: nil, gitHubDigest: digest)
            apps.append(SourceApp(name: info.name, bundleIdentifier: info.bundleIdentifier, developerName: path[0],
                localizedDescription: nil, iconURL: nil, iconPNG: info.icon, versions: [version]))
        }
        guard !apps.isEmpty else {
            throw AppSourceError.invalid(L10n.tr("GitHub Release \(release.tagName) 没有可下载的 IPA 附件。"))
        }
        return AppSourceCatalog(name: "\(owner)/\(repository)", apps: apps)
    }
}
