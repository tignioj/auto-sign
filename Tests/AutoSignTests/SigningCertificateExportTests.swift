import Foundation
import Security
import Testing
@testable import AutoSign

private func exportFixtureDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "AutoSignExport-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                           attributes: [.posixPermissions: 0o700])
    return directory
}

// macOS normally persists PKCS#12 imports. Keep all test identities out of the user's keychains.
@available(macOS 15, *)
private func importFixture(_ data: Data, password: String) -> (status: OSStatus, identity: SecIdentity?) {
    let options: [String: Any] = [kSecImportExportPassphrase as String: password,
                                  kSecImportToMemoryOnly as String: true]
    var items: CFArray?
    let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
    let records = items as? [[String: Any]]
    let identities = records?.compactMap { $0[kSecImportItemIdentity as String] } as? [SecIdentity]
    return (status, identities?.count == 1 ? identities?.first : nil)
}

private func addExportFixture(to keychain: SecKeychain) throws -> String {
    let directory = try exportFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/openssl")
    process.currentDirectoryURL = directory
    process.arguments = ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                         "-subj", "/CN=AutoSign Export Fixture", "-keyout", "key.pem", "-out", "cert.pem"]
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)

    let certificate = try Data(contentsOf: directory.appending(path: "cert.pem"))
    let pem = try Data(contentsOf: directory.appending(path: "key.pem")) + certificate
    let status = SecItemImport(pem as CFData, nil, nil, nil, [], nil, keychain, nil)
    try #require(status == errSecSuccess)
    return try #require(IndependentProvisioningService.certificateHash(certificate))
}

@Test func signingCertificateExportRequiresANonBlankPassword() {
    for password in ["", "1234567", "          ", "Test\0Password"] {
        #expect(!SigningCertificateExport.validPassword(password))
    }
    #expect(SigningCertificateExport.validPassword("Export-Fixture-2026!"))
}

@available(macOS 15, *)
@Test func signingCertificateExportProtectsTheExactCertificateAndMatchingPrivateKey() throws {
    // SecItemExport needs a file-backed key. Restrict both import and lookup to a disposable keychain.
    let directory = try exportFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let secret = UUID().uuidString
    var reference: SecKeychain?
    let created = SecKeychainCreate(directory.appending(path: "test.keychain").path, UInt32(secret.utf8.count),
                                    secret, false, nil, &reference)
    try #require(created == errSecSuccess)
    let keychain = try #require(reference)
    defer { #expect(SecKeychainDelete(keychain) == errSecSuccess) }

    let destination = directory.appending(path: "S2Arm.p12")
    let password = "Export-Fixture-2026!"
    let other = try addExportFixture(to: keychain)
    let fingerprint = try addExportFixture(to: keychain)
    try #require(other != fingerprint)
    #expect(throws: (any Error).self) {
        try SigningCertificateExport.export(fingerprint: String(repeating: "0", count: 40), password: password,
                                            to: destination, searchList: [keychain])
    }
    #expect(throws: (any Error).self) {
        try SigningCertificateExport.export(fingerprint: fingerprint, password: "          ",
                                            to: destination, searchList: [keychain])
    }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    try SigningCertificateExport.export(fingerprint: fingerprint.lowercased(), password: password,
                                        to: destination, searchList: [keychain])
    let data = try Data(contentsOf: destination)
    #expect(importFixture(data, password: "").status != errSecSuccess)
    #expect(importFixture(data, password: "Wrong-Fixture-2026!").status != errSecSuccess)
    let imported = importFixture(data, password: password)
    try #require(imported.status == errSecSuccess)
    let restored = try #require(imported.identity)
    var certificate: SecCertificate?
    let copied = SecIdentityCopyCertificate(restored, &certificate)
    try #require(copied == errSecSuccess)
    let restoredCertificate = try #require(certificate)
    #expect(IndependentProvisioningService.certificateHash(SecCertificateCopyData(restoredCertificate) as Data) == fingerprint)

    var privateKey: SecKey?
    let status = SecIdentityCopyPrivateKey(restored, &privateKey)
    try #require(status == errSecSuccess)
    let key = try #require(privateKey)
    let publicKey = try #require(SecCertificateCopyKey(restoredCertificate))
    let message = Data("AutoSign export test".utf8) as CFData
    let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA256
    let signature = try #require(SecKeyCreateSignature(key, algorithm, message, nil))
    #expect(SecKeyVerifySignature(publicKey, algorithm, message, signature, nil))
}

@Test func signingCertificateExportSavesWithOwnerOnlyPermissions() throws {
    let directory = try exportFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appending(path: "S2Arm.p12")
    try Data("old".utf8).write(to: destination)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
    let data = Data("fixture".utf8)
    try SigningCertificateExport.save(data, to: destination)
    #expect(try Data(contentsOf: destination) == data)
    let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
}

@Test func signingCertificateExportCleansUpFailedWrites() throws {
    let directory = try exportFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appending(path: "existing.p12")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    for url in [destination, directory.appending(path: "invalid.txt")] {
        #expect(throws: (any Error).self) { try SigningCertificateExport.save(Data("fixture".utf8), to: url) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["existing.p12"])
}
