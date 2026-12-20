// Executed with the production transport helper; no network or credentials.
let retryFixtureNow = Date(timeIntervalSince1970: 1_700_000_000)
let retryFixtureURL = URL(string: "https://gsa.apple.com/grandslam/GsService2")!

func tokenRequest(operation: String = "apptokens") -> URLRequest
{
    var request = URLRequest(url: retryFixtureURL)
    request.httpMethod = "POST"
    request.setValue("text/xml", forHTTPHeaderField: "Content-Type")
    request.setValue("unchanged-fixture", forHTTPHeaderField: "X-Fixture-Identity")
    request.httpBody = try! PropertyListSerialization.data(fromPropertyList: [
        "Header": ["Version": "1.0.1"],
        "Request": ["o": operation, "fixture": "must-not-be-reserialized"]
    ], format: .xml, options: 0)
    return request
}

private func tokenResponse(_ status: Int, retryAfter: String? = nil, appleError: Int? = nil) -> AutoSignAuthenticationTokenRetry.Response
{
    let body: Data
    if let appleError
    {
        body = try! PropertyListSerialization.data(fromPropertyList: [
            "Response": ["Status": ["ec": appleError, "hsc": 400]]
        ], format: .xml, options: 0)
    }
    else { body = Data("<html>fixture</html>".utf8) }
    let headers = retryAfter.map { ["Retry-After": $0] }
    return (body, HTTPURLResponse(url: retryFixtureURL, statusCode: status,
                                 httpVersion: "HTTP/1.1", headerFields: headers)!)
}

@discardableResult
private func runTokenTransport(_ results: [Result<AutoSignAuthenticationTokenRetry.Response, Error>],
                       request: URLRequest = tokenRequest(), expectedWaits: [TimeInterval] = []) -> Result<AutoSignAuthenticationTokenRetry.Response, Error>
{
    var calls = 0
    var completions = 0
    var waits: [TimeInterval] = []
    var scheduled: [() -> Void] = []
    var final: Result<AutoSignAuthenticationTokenRetry.Response, Error>?
    AutoSignAuthenticationTokenRetry.send(request, sendOnce: { sent, complete in
        // Retry the exact request, including body bytes, identity and endpoint.
        precondition(sent == request)
        precondition(sent.httpBody == request.httpBody)
        precondition(sent.allHTTPHeaderFields == request.allHTTPHeaderFields)
        precondition(calls < results.count)
        let result = results[calls]
        calls += 1
        complete(result)
    }, schedule: { delay, work in
        precondition(completions == 0)
        waits.append(delay)
        scheduled.append(work)
    }, now: { retryFixtureNow }, completion: { result in
        completions += 1
        final = result
    })
    while !scheduled.isEmpty
    {
        precondition(scheduled.count == 1 && waits.count <= 2)
        scheduled.removeFirst()()
    }
    precondition(calls == results.count && completions == 1 && waits == expectedWaits)
    let expected = results.last!
    switch (final!, expected)
    {
    case (.success(let actual), .success(let expected)):
        precondition(actual.0 == expected.0 && actual.1 === expected.1)
    case (.failure(let actual), .failure(let expected)):
        precondition(actual as NSError === expected as NSError)
    default: preconditionFailure("Final result changed")
    }
    return final!
}

// Recovery and exhaustion exercise the actual callback/scheduling state machine.
runTokenTransport([.success(tokenResponse(503)), .success(tokenResponse(200))], expectedWaits: [2])
runTokenTransport([.success(tokenResponse(502)), .success(tokenResponse(504)), .success(tokenResponse(200))], expectedWaits: [2, 4])
runTokenTransport([.success(tokenResponse(503)), .success(tokenResponse(503)), .success(tokenResponse(503))], expectedWaits: [2, 4])
let transportError = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
runTokenTransport([.failure(transportError)])
runTokenTransport([.success(tokenResponse(503)), .failure(transportError)], expectedWaits: [2])
for status in [200, 301, 400, 401, 403, 429, 500]
{
    runTokenTransport([.success(tokenResponse(status))])
}
for status in [200, 502, 503, 504]
{
    runTokenTransport([.success(tokenResponse(status, appleError: -80046))])
}
// Password/SRP and 2FA are outside the replay allowlist.
for operation in ["init", "complete", "validate", "", "APPTOKENS"]
{
    runTokenTransport([.success(tokenResponse(503))], request: tokenRequest(operation: operation))
}
for address in [
    "http://gsa.apple.com/grandslam/GsService2",
    "https://gsa.apple.com.example.test/grandslam/GsService2",
    "https://gsa.apple.com/grandslam/GsService2/validate",
    "https://gsa.apple.com/auth/verify/trusteddevice",
    "https://gsa.apple.com/auth/verify/phone/put?mode=sms",
    "https://gsa.apple.com/grandslam/GsService2?extra=1",
    "https://gsa.apple.com:444/grandslam/GsService2"
]
{
    var request = tokenRequest()
    request.url = URL(string: address)!
    runTokenTransport([.success(tokenResponse(503))], request: request)
}
for method in ["GET", "PUT", "DELETE"]
{
    var request = tokenRequest()
    request.httpMethod = method
    runTokenTransport([.success(tokenResponse(503))], request: request)
}
for body in [nil, Data("not a plist".utf8), Data(repeating: 32, count: 131_073)]
{
    var request = tokenRequest()
    request.httpBody = body
    runTokenTransport([.success(tokenResponse(503))], request: request)
}
// Honor Retry-After without shortening its wait; malformed values stop retries.
runTokenTransport([.success(tokenResponse(503, retryAfter: "0")), .success(tokenResponse(200))], expectedWaits: [2])
runTokenTransport([.success(tokenResponse(503, retryAfter: "15")), .success(tokenResponse(200))], expectedWaits: [15])
for header in ["16", "999999999999999999999999999", "-1", "1.5", "garbage", ""]
{
    runTokenTransport([.success(tokenResponse(503, retryAfter: header))])
}
let retryFixtureDateFormat = DateFormatter()
retryFixtureDateFormat.locale = Locale(identifier: "en_US_POSIX")
retryFixtureDateFormat.timeZone = TimeZone(secondsFromGMT: 0)
retryFixtureDateFormat.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
let allowedDate = retryFixtureDateFormat.string(from: retryFixtureNow.addingTimeInterval(10))
runTokenTransport([.success(tokenResponse(503, retryAfter: allowedDate)), .success(tokenResponse(200))], expectedWaits: [10])
let deferredDate = retryFixtureDateFormat.string(from: retryFixtureNow.addingTimeInterval(16))
runTokenTransport([.success(tokenResponse(503, retryAfter: deferredDate))])
let pastDate = retryFixtureDateFormat.string(from: retryFixtureNow.addingTimeInterval(-20))
runTokenTransport([.success(tokenResponse(503, retryAfter: pastDate)), .success(tokenResponse(200))], expectedWaits: [2])
