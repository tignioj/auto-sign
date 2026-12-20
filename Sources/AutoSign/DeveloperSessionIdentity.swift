import Foundation
@preconcurrency import AltSign

/// The client description used when Apple issued this account's developer token.
/// Device identifiers, ADI state and one-time passwords still come from the selected provider.
struct DeveloperSessionIdentity: Codable, Equatable, Sendable {
    var clientInfo: String
    var userAgent: String

    static var macOSCompatibility: Self {
        Self(clientInfo: AutoSignDeveloperTokenCompatibility.clientInfo,
             userAgent: AutoSignDeveloperTokenCompatibility.userAgent)
    }

    static func capture(from session: ALTAppleAPISession) throws -> Self? {
        guard let userAgent = session.autosignDeveloperUserAgent else { return nil }
        let identity = Self(clientInfo: session.anisetteData.deviceDescription, userAgent: userAgent)
        guard identity == .macOSCompatibility else { throw IndependentAccountError.invalidResponse }
        return identity
    }

    static func restore(credentials: AppleAccountCredentials, anisette: ALTAnisetteData) throws -> ALTAppleAPISession {
        let data: ALTAnisetteData
        if let identity = credentials.developerIdentity {
            guard identity == .macOSCompatibility else { throw IndependentAccountError.invalidResponse }
            data = AutoSignDeveloperTokenCompatibility.copyForDeveloperSession(anisette)
        } else {
            data = anisette
        }
        let session = ALTAppleAPISession(dsid: credentials.dsid, authToken: credentials.authToken, anisetteData: data)
        session.autosignDeveloperUserAgent = credentials.developerIdentity?.userAgent
        return session
    }
}
