// AutoSign developer-token transport: narrowly bounded retries, no account reauthentication.
private enum AutoSignAuthenticationTokenRetry
{
    typealias Response = (Data, HTTPURLResponse)
    typealias Completion = (Result<Response, Error>) -> Void

    static func delay(request: URLRequest, response: Response, retry: Int, now: Date) -> TimeInterval?
    {
        guard (0 ..< 2).contains(retry), request.httpMethod == "POST",
              request.url?.absoluteString == "https://gsa.apple.com/grandslam/GsService2",
              [502, 503, 504].contains(response.1.statusCode),
              let data = request.httpBody, data.count <= 131_072,
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let parameters = root["Request"] as? [String: Any], parameters["o"] as? String == "apptokens"
        else { return nil }

        // A definite Apple error is never retried, even if its HTTP status is 5xx.
        guard response.0.count <= 1_048_576 else { return nil }
        if let root = try? PropertyListSerialization.propertyList(from: response.0, format: nil) as? [String: Any]
        {
            let body = root["Response"] as? [String: Any] ?? root
            let status = body["Status"] as? [String: Any] ?? body
            if let code = status["ec"] as? Int, code != 0 { return nil }
        }

        let backoff: TimeInterval = retry == 0 ? 2 : 4
        guard let header = response.1.value(forHTTPHeaderField: "Retry-After") else { return backoff }
        let value = header.trimmingCharacters(in: .whitespacesAndNewlines)
        let requested: TimeInterval
        if !value.isEmpty, value.utf8.allSatisfy({ (48 ... 57).contains($0) }), let seconds = UInt64(value)
        {
            requested = TimeInterval(seconds)
        }
        else
        {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.timeZone = TimeZone(secondsFromGMT: 0)
            format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
            format.isLenient = false
            guard let date = format.date(from: value) else { return nil }
            requested = max(0, date.timeIntervalSince(now))
        }
        let delay = max(backoff, requested)
        // Do not shorten the server's requested wait. Invalid headers also stop retries.
        return delay <= 15 ? delay : nil
    }

    static func send(_ request: URLRequest,
                     sendOnce: @escaping (URLRequest, @escaping Completion) -> Void,
                     schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void,
                     now: @escaping () -> Date = Date.init,
                     completion: @escaping Completion)
    {
        func attempt(_ retry: Int)
        {
            sendOnce(request) { result in
                guard case .success(let response) = result,
                      let wait = delay(request: request, response: response, retry: retry, now: now())
                else { completion(result); return }
                schedule(wait) { attempt(retry + 1) }
            }
        }
        attempt(0)
    }
}

