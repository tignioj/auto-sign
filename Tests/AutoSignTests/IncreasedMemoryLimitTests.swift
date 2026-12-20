import Foundation
import Testing
@preconcurrency import AltSign
@testable import AutoSign

@Test func xcodeRequestsOnlyTheSelectedEntitlement() throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("Test Settings \(UUID())")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    #expect(try IncreasedMemoryLimit.xcodeSettings(enabled: false, in: work).isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: work.path).isEmpty)
    let settings = try IncreasedMemoryLimit.xcodeSettings(enabled: true, in: work)
    let file = work.appendingPathComponent("IncreasedMemoryLimit.entitlements")
    #expect(settings == ["CODE_SIGN_ENTITLEMENTS=\(file.path)"])
    let values = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
    #expect(values as? [String: Bool] == ["com.apple.developer.kernel.increased-memory-limit": true])
    #expect(!IncreasedMemoryLimit.granted("true"))
    #expect(!IncreasedMemoryLimit.granted(1))
}

@Test @MainActor func independentProvisioningAddsTheModernFeatureWithoutDroppingExistingFeatures() async throws {
    let app = ALTAppID(name: "Game", identifier: "APP", bundleIdentifier: "org.example.game", expirationDate: nil,
                       features: [.appGroups: true])
    await #expect(throws: AutoSignError.self) {
        try await IndependentProvisioningService.enableIncreasedMemoryLimit(for: app) { _ in
            throw IndependentAccountError.invalidResponse
        }
    }
    #expect(app.features[.increasedMemoryLimit] == nil)
    var updates = 0
    try await IndependentProvisioningService.enableIncreasedMemoryLimit(for: app) { request in
        updates += 1
        #expect(request.bundleIdentifier == "org.example.game")
        #expect(request.features[.appGroups] as? Bool == true)
        #expect(request.features[.increasedMemoryLimit] as? Bool == true)
        #expect(ALTFeature.increasedMemoryLimit.rawValue == "INCREASED_MEMORY_LIMIT")
        #expect(!ALTFeature.increasedMemoryLimit.isLegacy)
        #expect(ALTEntitlement.increasedMemoryLimit.rawValue == IncreasedMemoryLimit.key)
        return request
    }
    try await IndependentProvisioningService.enableIncreasedMemoryLimit(for: app) { request in
        updates += 1
        return request
    }
    #expect(updates == 1)
}

@Test func renewedProfileMustStillGrantTheRequestedMemoryEntitlement() throws {
    let now = Date()
    func profile(_ id: String, memory: Bool) -> ProvisioningProfile {
        ProvisioningProfile(name: "Demo", uuid: id, expirationDate: now.addingTimeInterval(id == "old" ? 3600 : 7200),
            applicationIdentifier: "TEAM.org.example.game", teamIdentifier: "TEAM", provisionedDevices: ["phone"],
            provisionsAllDevices: false, entitlements: [IncreasedMemoryLimit.key: .init(value: memory)], creationDate: now)
    }
    let original = profile("old", memory: true)
    let granted = profile("new", memory: true)
    let denied = profile("new", memory: false)
    try ProfileRenewalPolicy.validate(original: original, renewed: granted, bundleID: "org.example.game",
        deviceUDID: "phone", requestedAt: now, requireExtendedExpiry: true, increasedMemoryLimit: true)
    #expect(throws: AutoSignError.self) {
        try ProfileRenewalPolicy.validate(original: original, renewed: denied, bundleID: "org.example.game",
            deviceUDID: "phone", requestedAt: now, requireExtendedExpiry: true, increasedMemoryLimit: true)
    }
    try ProfileRenewalPolicy.validate(original: original, renewed: denied, bundleID: "org.example.game",
        deviceUDID: "phone", requestedAt: now, requireExtendedExpiry: true, increasedMemoryLimit: false)
}
