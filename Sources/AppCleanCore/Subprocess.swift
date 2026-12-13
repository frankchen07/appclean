import Foundation

enum Subprocess {
    /// stdout of a finished process, or nil if it couldn't launch, exited non-zero, or ran past the timeout
    /// (Spotlight can hang while reindexing). stderr is discarded.
    static func output(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }

        // Drain concurrently: a full pipe would block the child and look like a hang.
        let collected = Collected()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            collected.data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            done.wait()
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: collected.data, as: UTF8.self)
    }

    private final class Collected: @unchecked Sendable {
        var data = Data()
    }
}
