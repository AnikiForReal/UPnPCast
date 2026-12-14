import Foundation

final class FFmpegProcess {
    private var process: Process?
    private let lock = NSLock()
    private var _isRunning = false

    var onLog: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isRunning
    }

    func start(executable: URL, arguments: [String]) throws -> FileHandle {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.onLog?(String(decoding: data, as: UTF8.self))
        }
        process.terminationHandler = { [weak self] finished in
            self?.lock.lock()
            self?._isRunning = false
            self?.lock.unlock()
            self?.onExit?(finished.terminationStatus)
        }
        try process.run()
        self.process = process
        lock.lock()
        _isRunning = true
        lock.unlock()
        return stdout.fileHandleForReading
    }

    func stop() {
        process?.terminate()
        process = nil
        lock.lock()
        _isRunning = false
        lock.unlock()
    }
}