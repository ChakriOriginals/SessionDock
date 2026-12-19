import CoreServices
import Foundation

struct FileChange: Sendable {
    var paths: Set<String>
    /// FSEvents lost track of single files, so everything has to be looked at again.
    var needsRescan: Bool
}

enum FileWatcher {
    /// Changes below the given folders, grouped over half a second. Stops when the stream is no longer read.
    static func changes(in folders: [String]) -> AsyncStream<FileChange> {
        AsyncStream { continuation in
            let receiver = Receiver(continuation)
            var context = FSEventStreamContext()
            context.info = Unmanaged.passUnretained(receiver).toOpaque()

            let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
                guard let info,
                      let paths = Unmanaged<CFArray>.fromOpaque(rawPaths).takeUnretainedValue() as? [String]
                else { return }
                let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
                Unmanaged<Receiver>.fromOpaque(info).takeUnretainedValue().continuation.yield(FileChange(
                    paths: Set(paths),
                    needsRescan: UnsafeBufferPointer(start: flags, count: count).contains { $0 & lost != 0 }))
            }
            guard let stream = FSEventStreamCreate(
                nil, callback, &context, folders as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
            ) else { return continuation.finish() }

            let queue = DispatchQueue(label: "SessionDock.FileWatcher")
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)

            nonisolated(unsafe) let runningStream = stream
            continuation.onTermination = { _ in
                queue.async {
                    FSEventStreamStop(runningStream)
                    FSEventStreamInvalidate(runningStream)
                    FSEventStreamRelease(runningStream)
                    withExtendedLifetime(receiver) {}  // the callback uses it until here
                }
            }
        }
    }

    private final class Receiver: Sendable {
        let continuation: AsyncStream<FileChange>.Continuation
        init(_ continuation: AsyncStream<FileChange>.Continuation) { self.continuation = continuation }
    }
}
