// AutoSign token-only compatibility: preserve the provider's device and SRP session.
public enum AutoSignDeveloperTokenCompatibility
{
    public static let clientInfo = "<Mac15,7> <macOS;27.0;26A5378j> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    public static let userAgent = "akd/1.0 CFNetwork/808.1.4"

    public static func copyForDeveloperSession(_ data: ALTAnisetteData) -> ALTAnisetteData
    {
        ALTAnisetteData(machineID: data.machineID, oneTimePassword: data.oneTimePassword,
            localUserID: data.localUserID, routingInfo: data.routingInfo,
            deviceUniqueIdentifier: data.deviceUniqueIdentifier, deviceSerialNumber: data.deviceSerialNumber,
            deviceDescription: clientInfo, date: data.date, locale: data.locale, timeZone: data.timeZone)
    }

    typealias Token = (value: String, anisetteData: ALTAnisetteData, userAgent: String?)

    static func fetch(app: String, parameters: [String: Any], anisetteData: ALTAnisetteData,
                      send: @escaping (ALTAnisetteData, String?, @escaping (Result<String, Error>) -> Void) -> Void,
                      completion: @escaping (Result<Token, Error>) -> Void)
    {
        send(anisetteData, nil) { result in
            switch result
            {
            case .success(let token): completion(.success((token, anisetteData, nil)))
            case .failure(let error):
                let detail = error as NSError
                guard app == "com.apple.gs.xcode.auth", parameters["o"] as? String == "apptokens",
                      parameters["app"] as? [String] == [app],
                      detail.domain == ALTUnderlyingAppleAPIErrorDomain, detail.code == -80046,
                      anisetteData.deviceDescription.contains("<Windows;") || anisetteData.deviceDescription.contains("<Android;")
                else { completion(.failure(error)); return }

                // One compatibility attempt with another client claim. No password,
                // verification code, device identity, ADI blob, or token payload changes.
                let developerData = copyForDeveloperSession(anisetteData)
                send(developerData, userAgent) { result in
                    switch result
                    {
                    case .success(let token): completion(.success((token, developerData, userAgent)))
                    case .failure(let error):
                        let detail = error as NSError
                        var information = detail.userInfo
                        information["AutoSignAuthenticationClient"] = "macos-token-compatibility"
                        completion(.failure(NSError(domain: detail.domain, code: detail.code, userInfo: information)))
                    }
                }
            }
        }
    }
}

