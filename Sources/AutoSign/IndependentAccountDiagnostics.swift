import Foundation
import AnisetteKit
@preconcurrency import AltSign

@MainActor
enum IndependentAccountDiagnostics {
    /// Read-only account verification in a fresh signed app process. Outputs no
    /// password, token, DSID, anisette header, private key, or email address.
    static func run(includeRegisteredDevices: Bool = false) async {
        var report: [String: Any] = ["checkedAt": ISO8601DateFormatter().string(from: Date()),
            "screenLocked": XcodeCredentialAccess.currentState() == .locked,
            "authenticationSource": WindowsAnisetteProvider.configuredURL == nil ? "local" : "windows-service",
            "independentEnabled": IndependentAccountModel.isEnabled]
        do {
            let lock = try SigningOperationLock()
            defer { withExtendedLifetime(lock) {} }
            try AppleAccountStore.checkAvailability()
            report["keychainAvailable"] = true
            let anisette = try await LocalAnisetteProvider.fetch()
            report["deviceAuthenticationAvailable"] = true
            if let credentials = try AppleAccountStore.load() {
                report["keychainReadable"] = true
                let session = try DeveloperSessionIdentity.restore(credentials: credentials, anisette: anisette)
                report["developerTokenCompatibility"] = credentials.developerIdentity != nil
                let teams = try await AltAppleBridge.teams(account: IndependentProvisioningService.makeAccount(credentials), session: session)
                report["appleSessionValid"] = !teams.isEmpty
                report["freeTeamAvailable"] = teams.contains { $0.type == .free }
                guard let team = teams.first(where: { $0.identifier == IndependentAccountModel.shared.selectedTeamID }) else {
                    throw IndependentAccountError.teamMismatch
                }
                report["selectedTeamIsFree"] = team.type == .free
                if includeRegisteredDevices {
                    let devices: [ALTDevice] = try await AltAppleBridge.value {
                        ALTAppleAPI.shared.fetchDevices(for: team, types: [.iphone, .ipad], session: session, completionHandler: $0)
                    }
                    // This API exposes no registration status or expiry. A returned
                    // device must not be interpreted as a currently occupied slot.
                    report["registeredDevices"] = devices.sorted { $0.identifier < $1.identifier }.map { device in
                        ["name": device.name,
                         "type": device.type == .ipad ? "iPad" : (device.type == .iphone ? "iPhone" : "unknown"),
                         "udidSuffix": String(device.identifier.suffix(8))]
                    }
                    report["returnedIPhoneCount"] = devices.filter { $0.type == .iphone }.count
                    report["returnedIPadCount"] = devices.filter { $0.type == .ipad }.count
                } else {
                    let certificates: [ALTCertificate] = try await AltAppleBridge.value {
                        ALTAppleAPI.shared.fetchCertificates(for: team, session: session, completionHandler: $0)
                    }
                    let identities = try await SigningService.identities()
                    report["developmentCertificateHashes"] = certificates.compactMap { $0.data.flatMap(IndependentProvisioningService.certificateHash) }.sorted()
                    report["developmentCertificateCount"] = certificates.count
                    report["reusableSigningIdentity"] = IndependentProvisioningService.reusableIdentity(certificates: certificates, identities: identities) != nil
                }
            } else { report["signInRequired"] = true }
        } catch {
            if let local = error as? AutoSignError {
                report["localError"] = local.localizedDescription
            }
            if let anisette = error as? AnisetteKit.AnisetteError {
                switch anisette {
                case .adiError(let code, _): report["adiErrorCode"] = code
                case .loaderFailed(let reason): report["loaderError"] = String(reason.prefix(200))
                case .httpError(let code, _): report["httpErrorCode"] = code
                case .readFailure: report["anisetteReadFailure"] = true
                default: break
                }
            }
            let error = error as NSError
            report["errorDomain"] = error.domain
            report["errorCode"] = error.code
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
    }
}
