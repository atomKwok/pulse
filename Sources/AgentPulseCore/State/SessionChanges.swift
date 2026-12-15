import Foundation

/// Coalesce filesystem writes while a read is in flight. The timer recovers
/// from replaced files, disappearing processes and newly installed clients.
final class SessionChanges {
    let events: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    private var sources: [String: DispatchSourceFileSystemObject] = [:]

    init() {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        events = stream
        signal = continuation
        timer.schedule(deadline: .now(), repeating: .seconds(10), leeway: .seconds(1))
        timer.setEventHandler { continuation.yield(()) }
        timer.resume()
    }

    func requestScan() { signal.yield(()) }

    func watch(_ requested: Set<String>) {
        // A new installation may create the session directory or database
        // after startup. Subscribe to the closest parent until it exists.
        let paths = Set(requested.map { path in
            var url = URL(fileURLWithPath: path)
            while url.path != "/" && !FileManager.default.fileExists(atPath: url.path) {
                url = url.deletingLastPathComponent()
            }
            return url.path
        })
        for (path, source) in sources where !paths.contains(path) || source.isCancelled {
            source.cancel()
            sources[path] = nil
        }
        for path in paths where sources[path] == nil {
            let fd = open(path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .revoke], queue: .global(qos: .utility))
            source.setEventHandler { [signal] in
                if !source.data.intersection([.delete, .rename, .revoke]).isEmpty { source.cancel() }
                signal.yield(())
            }
            source.setCancelHandler { close(fd) }
            sources[path] = source
            source.resume()
        }
    }

    deinit {
        signal.finish()
        timer.cancel()
        for source in sources.values { source.cancel() }
    }
}
