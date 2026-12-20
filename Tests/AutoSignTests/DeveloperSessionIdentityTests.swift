import Foundation
import Testing
@preconcurrency import AltSign
@testable import AutoSign

@Test func credentialsSavedBeforeDeveloperCompatibilityStillDecodeAndUseProviderIdentity() throws {
    let legacy = Data(#"{"email":"old@example.test","password":"fixture-password","dsid":"fixture-old-dsid","authToken":"fixture-old-token","firstName":"Fixture","lastName":"User","authenticatedAt":0}"#.utf8)
    let credentials = try JSONDecoder().decode(AppleAccountCredentials.self, from: legacy)
    #expect(credentials.developerIdentity == nil)
    #expect(credentials.authenticationProvider == nil)
    let provider = developerIdentityAnisette("legacy")
    let restored = try DeveloperSessionIdentity.restore(credentials: credentials, anisette: provider)
    #expect(restored.dsid == "fixture-old-dsid")
    #expect(restored.authToken == "fixture-old-token")
    #expect(restored.autosignDeveloperUserAgent == nil)
    #expect(restored.anisetteData.deviceDescription == provider.deviceDescription)
    expectFreshDeviceData(restored.anisetteData, matches: provider)
    #expect(try DeveloperSessionIdentity.capture(from: restored) == nil)
}

@Test func developerIdentityRoundTripUsesFreshProviderDataWithoutChangingTheProvider() throws {
    let initial = developerIdentityAnisette("initial")
    let initialSnapshot = initial.copy() as! ALTAnisetteData
    let compatibilityData = AutoSignDeveloperTokenCompatibility.copyForDeveloperSession(initial)
    #expect(compatibilityData !== initial)
    #expect(compatibilityData.deviceDescription == AutoSignDeveloperTokenCompatibility.clientInfo)
    expectFreshDeviceData(compatibilityData, matches: initial)
    let authenticated = ALTAppleAPISession(dsid: "fixture-compat-dsid", authToken: "fixture-compat-token", anisetteData: compatibilityData)
    authenticated.autosignDeveloperUserAgent = AutoSignDeveloperTokenCompatibility.userAgent
    let captured = try #require(try DeveloperSessionIdentity.capture(from: authenticated))
    #expect(captured == .macOSCompatibility)

    var credentials = developerIdentityCredentials("compat@example.test")
    credentials.developerIdentity = captured
    let saved = try JSONEncoder().encode(credentials)
    let decoded = try JSONDecoder().decode(AppleAccountCredentials.self, from: saved)
    #expect(decoded.developerIdentity == captured)
    let json = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
    let identityJSON = try #require(json["developerIdentity"] as? [String: String])
    #expect(Set(identityJSON.keys) == ["clientInfo", "userAgent"])

    let fresh = developerIdentityAnisette("fresh", date: Date(timeIntervalSince1970: 1_800_000_100))
    let freshSnapshot = fresh.copy() as! ALTAnisetteData
    let restored = try DeveloperSessionIdentity.restore(credentials: decoded, anisette: fresh)
    #expect(restored.dsid == decoded.dsid)
    #expect(restored.authToken == decoded.authToken)
    #expect(restored.autosignDeveloperUserAgent == captured.userAgent)
    #expect(restored.anisetteData.deviceDescription == captured.clientInfo)
    #expect(restored.anisetteData !== fresh)
    expectFreshDeviceData(restored.anisetteData, matches: fresh)
    #expect(restored.anisetteData.machineID != initial.machineID)
    #expect(restored.anisetteData.oneTimePassword != initial.oneTimePassword)
    #expect(initial == initialSnapshot)
    #expect(fresh == freshSnapshot)

    restored.anisetteData.deviceDescription = "modified-session-only"
    restored.anisetteData.oneTimePassword = "modified-session-otp"
    #expect(fresh == freshSnapshot)
}

@Test func compatibilityIdentityStaysWithItsOwnAccountAndDoesNotAffectLegacySessions() throws {
    let sharedProvider = developerIdentityAnisette("shared")
    var compatibilityCredentials = developerIdentityCredentials("compat@example.test")
    compatibilityCredentials.developerIdentity = .macOSCompatibility
    let oldCredentials = developerIdentityCredentials("old@example.test")
    let compatibility = try DeveloperSessionIdentity.restore(credentials: compatibilityCredentials, anisette: sharedProvider)
    let old = try DeveloperSessionIdentity.restore(credentials: oldCredentials, anisette: sharedProvider)
    #expect(compatibility.dsid != old.dsid)
    #expect(compatibility.authToken != old.authToken)
    #expect(compatibility.autosignDeveloperUserAgent == AutoSignDeveloperTokenCompatibility.userAgent)
    #expect(old.autosignDeveloperUserAgent == nil)
    #expect(old.anisetteData.deviceDescription == sharedProvider.deviceDescription)
    #expect(old.anisetteData.deviceDescription != compatibility.anisetteData.deviceDescription)
    #expect(try DeveloperSessionIdentity.capture(from: old) == nil)
    #expect(try DeveloperSessionIdentity.capture(from: compatibility) == .macOSCompatibility)
    compatibility.autosignDeveloperUserAgent = "changed-only-for-compatibility-session"
    compatibility.anisetteData.machineID = "changed-only-for-compatibility-session"
    #expect(old.autosignDeveloperUserAgent == nil)
    #expect(old.anisetteData.machineID == sharedProvider.machineID)
    #expect(oldCredentials.developerIdentity == nil)
}

@Test func unrecognizedPersistedDeveloperIdentitiesFailBeforeReturningASession() throws {
    let allowed = DeveloperSessionIdentity.macOSCompatibility
    let invalid = [
        DeveloperSessionIdentity(clientInfo: "unexpected-provider-description", userAgent: allowed.userAgent),
        DeveloperSessionIdentity(clientInfo: allowed.clientInfo, userAgent: "unexpected-provider-agent"),
        DeveloperSessionIdentity(clientInfo: "", userAgent: "")
    ]
    let provider = developerIdentityAnisette("invalid")
    let snapshot = provider.copy() as! ALTAnisetteData
    for identity in invalid {
        var credentials = developerIdentityCredentials("invalid@example.test")
        credentials.developerIdentity = identity
        let decoded = try JSONDecoder().decode(AppleAccountCredentials.self, from: JSONEncoder().encode(credentials))
        #expect(throws: IndependentAccountError.self) {
            try DeveloperSessionIdentity.restore(credentials: decoded, anisette: provider)
        }
        #expect(provider == snapshot)
    }
}

@Test func malformedSavedDeveloperIdentityDoesNotFallBackToTheProvider() throws {
    let encoded = try JSONEncoder().encode(developerIdentityCredentials("malformed@example.test"))
    let base = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let malformed: [Any] = ["not-an-object", ["clientInfo": "missing-agent"], ["clientInfo": 7, "userAgent": "invalid-type"]]
    for identity in malformed {
        var object = base
        object["developerIdentity"] = identity
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppleAccountCredentials.self, from: data) }
    }
}

@Test func normalReauthenticationCanClearPreviouslySavedCompatibility() throws {
    var credentials = developerIdentityCredentials("reauth@example.test")
    credentials.developerIdentity = .macOSCompatibility
    let session = ALTAppleAPISession(dsid: "new-fixture-dsid", authToken: "new-fixture-token",
        anisetteData: developerIdentityAnisette("normal-reauth"))
    #expect(session.autosignDeveloperUserAgent == nil)
    credentials.developerIdentity = try DeveloperSessionIdentity.capture(from: session)
    credentials.dsid = session.dsid
    credentials.authToken = session.authToken
    let decoded = try JSONDecoder().decode(AppleAccountCredentials.self, from: JSONEncoder().encode(credentials))
    #expect(decoded.developerIdentity == nil)
    let restored = try DeveloperSessionIdentity.restore(credentials: decoded, anisette: developerIdentityAnisette("later"))
    #expect(restored.autosignDeveloperUserAgent == nil)
    #expect(restored.dsid == "new-fixture-dsid")
    #expect(restored.authToken == "new-fixture-token")
}

@Test func arbitraryProviderIdentityCannotBecomeASavedDeveloperOverride() throws {
    let provider = developerIdentityAnisette("arbitrary-provider")
    let session = ALTAppleAPISession(dsid: "fixture", authToken: "fixture", anisetteData: provider)
    // A normal provider description is not itself an instruction to persist an override.
    #expect(try DeveloperSessionIdentity.capture(from: session) == nil)
    session.autosignDeveloperUserAgent = AutoSignDeveloperTokenCompatibility.userAgent
    #expect(throws: IndependentAccountError.self) { try DeveloperSessionIdentity.capture(from: session) }
    session.anisetteData.deviceDescription = AutoSignDeveloperTokenCompatibility.clientInfo
    session.autosignDeveloperUserAgent = "server-returned-untrusted-agent"
    #expect(throws: IndependentAccountError.self) { try DeveloperSessionIdentity.capture(from: session) }
    #expect(provider.deviceDescription == developerFixtureWindowsDescription)
}

private let developerFixtureWindowsDescription = "<PC> <Windows;6.2(0,0);9200> <com.apple.AuthKit/1 (com.apple.iTunes/12.13.11.1)>"

private func developerIdentityCredentials(_ email: String) -> AppleAccountCredentials {
    AppleAccountCredentials(email: email, password: "fixture-password", dsid: "fixture-dsid-" + email,
        authToken: "fixture-token-" + email, firstName: "Fixture", lastName: "User",
        authenticatedAt: Date(timeIntervalSince1970: 1_800_000_000), authenticationProvider: "http://127.0.0.1:6969")
}

private func developerIdentityAnisette(_ suffix: String, date: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> ALTAnisetteData {
    ALTAnisetteData(machineID: "fixture-machine-" + suffix, oneTimePassword: "fixture-otp-" + suffix,
        localUserID: "fixture-local-user-" + suffix, routingInfo: 17_106_176,
        deviceUniqueIdentifier: "fixture-device-" + suffix, deviceSerialNumber: "fixture-serial-" + suffix,
        deviceDescription: developerFixtureWindowsDescription, date: date,
        locale: Locale(identifier: "zh_Hans_CN"), timeZone: TimeZone(secondsFromGMT: 28_800)!)
}

private func expectFreshDeviceData(_ actual: ALTAnisetteData, matches expected: ALTAnisetteData) {
    #expect(actual.machineID == expected.machineID)
    #expect(actual.oneTimePassword == expected.oneTimePassword)
    #expect(actual.localUserID == expected.localUserID)
    #expect(actual.routingInfo == expected.routingInfo)
    #expect(actual.deviceUniqueIdentifier == expected.deviceUniqueIdentifier)
    #expect(actual.deviceSerialNumber == expected.deviceSerialNumber)
    #expect(actual.date == expected.date)
    #expect(actual.locale == expected.locale)
    #expect(actual.timeZone == expected.timeZone)
}
