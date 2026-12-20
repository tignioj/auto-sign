import AutoSignLocalization
import Foundation

enum ExtensionSigningMode: String, Codable, Sendable {
    case mainOnly, skipWidgets, includeAll

    static let preferenceKey = "extensionSigningMode"

    static func load(from preferences: UserDefaults) -> Self {
        preferences.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .mainOnly
    }

    func skippedPaths(in items: [AppExtensionInfo]) -> Set<String> {
        switch self {
        case .mainOnly: return Set(items.map(\.id))
        case .includeAll: return []
        case .skipWidgets:
            let widgets = Set(items.filter(\.isWidget).map(\.id))
            return Set(items.compactMap { item in
                widgets.contains(item.id) || widgets.contains(where: { item.id.hasPrefix($0 + "/") }) ? item.id : nil
            })
        }
    }
}

/// The preview and the signer classify extensions from the same metadata.
/// Paths are relative to the enclosing application, never supplied by a preference.
struct AppExtensionInfo: Identifiable, Sendable {
    let id: String
    let bundleIdentifier: String
    let name: String
    let extensionPoint: String?
    var isWidget: Bool {
        extensionPoint == "com.apple.widgetkit-extension" || extensionPoint == "com.apple.widget-extension"
    }
    var isEmbeddedApp: Bool { id.lowercased().hasSuffix(".app") }

    var typeName: String {
        if isWidget { return L10n.tr("小组件") }
        if isEmbeddedApp { return id.lowercased().hasPrefix("watch/") ? "Apple Watch" : "App Clip" }
        if id.lowercased().hasSuffix(".xpc") { return "XPC" }
        switch extensionPoint {
        case "com.apple.share-services": return L10n.tr("分享扩展")
        case "com.apple.usernotifications.service": return L10n.tr("通知服务")
        case "com.apple.keyboard-service": return L10n.tr("键盘扩展")
        default: return extensionPoint ?? L10n.tr("应用扩展")
        }
    }

    static func isExtensionPath(_ path: String) -> Bool {
        let lower = path.lowercased()
        if lower.hasSuffix(".appex") || lower.hasSuffix(".xpc") { return true }
        return lower.hasSuffix(".app") && (lower.hasPrefix("watch/") || lower.hasPrefix("appclips/"))
    }

    init(path: String, data: Data) throws {
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = plist["CFBundleIdentifier"] as? String, !identifier.isEmpty else {
            throw AutoSignError.invalidIPA(L10n.tr("无法读取 \(path) 的应用标识。"))
        }
        id = path
        bundleIdentifier = identifier
        name = plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String
            ?? (path as NSString).lastPathComponent
        let ext = plist["NSExtension"] as? [String: Any]
        let attributes = plist["EXAppExtensionAttributes"] as? [String: Any]
        extensionPoint = ext?["NSExtensionPointIdentifier"] as? String ?? attributes?["EXExtensionPointIdentifier"] as? String
    }

    /// Read the extracted copy again, even when a preview was shown. A source
    /// download or a file replaced after selection can contain different code.
    static func scan(in app: URL) throws -> [AppExtensionInfo] {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey]
        guard try app.resourceValues(forKeys: keys).isSymbolicLink == false,
              let files = FileManager.default.enumerator(at: app, includingPropertiesForKeys: Array(keys),
                                                         options: [.producesRelativePathURLs]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var results: [AppExtensionInfo] = []
        for case let url as URL in files {
            let path = url.relativePath
            guard isExtensionPath(path) else { continue }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isSymbolicLink == false else { throw CocoaError(.fileReadCorruptFile) }
            guard values.isDirectory == true else { continue }
            let plist = url.appendingPathComponent("Info.plist")
            guard try plist.resourceValues(forKeys: keys).isSymbolicLink == false else {
                throw CocoaError(.fileReadCorruptFile)
            }
            results.append(try AppExtensionInfo(path: path, data: Data(contentsOf: plist)))
        }
        return results.sorted { $0.id < $1.id }
    }
}
