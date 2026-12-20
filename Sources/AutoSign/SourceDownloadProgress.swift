import AutoSignLocalization
import Foundation

public struct SourceDownloadProgress: Codable, Equatable, Sendable {
    public let receivedBytes: Int64
    public let totalBytes: Int64?

    var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0, (0...totalBytes).contains(receivedBytes) else { return nil }
        return Double(receivedBytes) / Double(totalBytes)
    }

    var description: String {
        let style = ByteCountFormatStyle(style: .file, spellsOutZero: false, locale: L10n.locale)
        let received = receivedBytes.formatted(style)
        if let totalBytes, let fractionCompleted {
            let total = totalBytes.formatted(style)
            let percent = Int(fractionCompleted * 100)
            return L10n.tr("正在下载 IPA：\(received) / \(total)（\(percent)%）")
        }
        return L10n.tr("正在下载 IPA：已接收 \(received)")
    }
}

private final class SourceDownloadObserver: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let catalogSize: Int64?
    private let updates: AsyncStream<SourceDownloadProgress>.Continuation
    // One observer per transfer. URLSession assigns its task once before starting the request.
    private var observation: NSKeyValueObservation?

    init(catalogSize: Int64?, updates: AsyncStream<SourceDownloadProgress>.Continuation) {
        self.catalogSize = catalogSize
        self.updates = updates
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.observe(\.countOfBytesReceived, options: [.new]) { [updates, catalogSize] task, _ in
            let received = task.countOfBytesReceived
            guard received > 0 else { return }
            let responseSize = task.countOfBytesExpectedToReceive
            let total = responseSize > 0 ? responseSize : catalogSize
            updates.yield(SourceDownloadProgress(receivedBytes: received, totalBytes: total))
        }
    }
}

extension AppSourceService {
    // The async download API writes directly to disk. It does not forward didWriteData
    // to the per-task delegate, so observe the task's cumulative byte count instead.
    func downloadFile(for request: URLRequest, catalogSize: Int64?,
                      progress: @escaping @MainActor @Sendable (SourceDownloadProgress?) -> Void) async throws -> (URL, URLResponse) {
        let total = catalogSize.flatMap { $0 > 0 ? $0 : nil }
        await progress(SourceDownloadProgress(receivedBytes: 0, totalBytes: total))
        let (stream, updates) = AsyncStream<SourceDownloadProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = SourceDownloadObserver(catalogSize: total, updates: updates)
        async let file = {
            defer { updates.finish() }
            return try await session.download(for: request, delegate: observer)
        }()

        // During each pause the stream keeps the newest reading. A stall after a burst
        // still displays its last byte count, even if no further packets arrive.
        for await sample in stream {
            guard !Task.isCancelled else { break }
            await progress(sample)
            if sample.receivedBytes != sample.totalBytes {
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return try await file
    }
}
