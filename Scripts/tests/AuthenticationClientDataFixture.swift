final class ALTAppleAPI
{
    let dateFormatter = ISO8601DateFormatter()
    // INSERT ACTUAL CLIENT DATA FACTORY HERE
}

let clientDataAPI = ALTAppleAPI()
for (index, locale) in ["zh_CN", "en_GB"].enumerated()
{
    let original = ALTAnisetteData(machineID: "fixture-machine-\(index)", oneTimePassword: "fixture-otp-\(index)",
        localUserID: "fixture-local-user-\(index)", routingInfo: 4_294_967_311 + UInt64(index),
        deviceUniqueIdentifier: "fixture-device-\(index)", deviceSerialNumber: "excluded-serial",
        deviceDescription: "<PC> <Windows;6.2> <iTunes>", date: Date(timeIntervalSince1970: 1_700_000_000),
        locale: Locale(identifier: locale), timeZone: TimeZone(secondsFromGMT: index * 28_800)!)
    let expectedStrings = [
        "bootstrap": "true", "icscrec": "true", "pbe": "false", "prkgen": "true", "svct": "iCloud",
        "loc": locale, "X-Apple-Locale": locale,
        "X-Apple-I-Client-Time": "2023-11-14T22:13:20Z",
        "X-Apple-I-TimeZone": original.timeZone.abbreviation() ?? original.timeZone.identifier,
        "X-Apple-I-MD": "fixture-otp-\(index)", "X-Apple-I-MD-M": "fixture-machine-\(index)",
        "X-Apple-I-MD-LU": "fixture-local-user-\(index)", "X-Mme-Device-Id": "fixture-device-\(index)"
    ]
    let compatibility = AutoSignDeveloperTokenCompatibility.copyForDeveloperSession(original)
    precondition(compatibility !== original)
    precondition(original.deviceDescription == "<PC> <Windows;6.2> <iTunes>")
    precondition(compatibility.deviceDescription == AutoSignDeveloperTokenCompatibility.clientInfo)
    // The fallback's different client claim cannot change the identity in its CPD.
    for data in [original, compatibility]
    {
        let cpd = clientDataAPI.makeClientDictionary(anisetteData: data)
        precondition(Set(cpd.keys) == Set(expectedStrings.keys).union(["X-Apple-I-MD-RINFO"]))
        for (key, value) in expectedStrings { precondition(cpd[key] as? String == value, key) }
        precondition(type(of: cpd["X-Apple-I-MD-RINFO"]!) == UInt64.self)
        precondition(cpd["X-Apple-I-MD-RINFO"] as? UInt64 == 4_294_967_311 + UInt64(index))
        // Verify the real serialized wire dictionary, including integer rather than text routing info.
        let body = try PropertyListSerialization.data(fromPropertyList: cpd, format: .xml, options: 0)
        let decoded = try PropertyListSerialization.propertyList(from: body, format: nil) as! [String: Any]
        precondition(decoded["X-Apple-I-MD-RINFO"] is NSNumber)
        precondition(!(decoded["X-Apple-I-MD-RINFO"] is String))
        precondition((decoded["X-Apple-I-MD-RINFO"] as! NSNumber).uint64Value == original.routingInfo)
        for (key, value) in expectedStrings { precondition(decoded[key] as? String == value, key) }
        precondition(cpd["X-Apple-I-SRL-NO"] == nil && cpd["X-Mme-Legacy-Device-Id"] == nil)
    }
}
