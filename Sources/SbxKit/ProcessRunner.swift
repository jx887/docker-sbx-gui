import Foundation

public struct CommandResult: Sendable {
    public let executable: String
    public let args: [String]
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let duration: TimeInterval
    public let timedOut: Bool

    public var ok: Bool { exitCode == 0 && !timedOut }

    public var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// The most useful one-line-ish explanation of a failure.
    public var errorMessage: String {
        if timedOut { return "Command timed out: \(commandLine)" }
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !err.isEmpty { return err }
        let out = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "Command failed with exit code \(exitCode)" : out
    }

    public var commandLine: String {
        (["sbx"] + args).map(ShellQuote.quote).joined(separator: " ")
    }
}

public enum ShellQuote {
    public static func quote(_ s: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:=,@%+")
        if !s.isEmpty, s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Collects a pipe's output without blocking forever if a child process
/// (e.g. a daemon spawned by the CLI) inherits the pipe and keeps it open.
private final class PipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let eof = DispatchSemaphore(value: 0)
    private let handle: FileHandle

    init(_ pipe: Pipe) {
        handle = pipe.fileHandleForReading
        handle.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard let self else { return }
            if chunk.isEmpty {
                h.readabilityHandler = nil
                self.eof.signal()
            } else {
                self.lock.lock()
                self.buffer.append(chunk)
                self.lock.unlock()
            }
        }
    }

    func finish(grace: TimeInterval) -> String {
        _ = eof.wait(timeout: .now() + grace)
        handle.readabilityHandler = nil
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: buffer, as: UTF8.self)
    }
}

public enum ProcessRunner {
    /// Directories GUI apps don't get on PATH by default but CLIs commonly live in.
    public static let extraPathDirs = [
        "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin",
        NSHomeDirectory() + "/.local/bin", NSHomeDirectory() + "/bin",
    ]

    public static func environment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var parts = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for dir in extraPathDirs.reversed() where !parts.contains(dir) {
            parts.insert(dir, at: 0)
        }
        env["PATH"] = parts.joined(separator: ":")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        return env
    }

    public static func run(
        executable: String,
        args: [String],
        timeout: TimeInterval = 60
    ) async -> CommandResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: runSync(executable: executable, args: args, timeout: timeout))
            }
        }
    }

    public static func runSync(executable: String, args: [String], timeout: TimeInterval) -> CommandResult {
        let start = Date()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = environment()
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let out = PipeCollector(outPipe)
        let err = PipeCollector(errPipe)

        do {
            try process.run()
        } catch {
            return CommandResult(
                executable: executable, args: args, exitCode: -1, stdout: "",
                stderr: "Failed to launch \(executable): \(error.localizedDescription)",
                duration: 0, timedOut: false
            )
        }

        let timedOut = TimeoutFlag()
        let killer = DispatchWorkItem {
            if process.isRunning {
                timedOut.set()
                process.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()

        return CommandResult(
            executable: executable,
            args: args,
            exitCode: process.terminationStatus,
            stdout: out.finish(grace: 1.5),
            stderr: err.finish(grace: 0.5),
            duration: Date().timeIntervalSince(start),
            timedOut: timedOut.value
        )
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.lock(); flag = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

public enum SbxLocator {
    public static var candidates: [String] {
        ProcessRunner.extraPathDirs.map { $0 + "/sbx" }
    }

    public static func isExecutable(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
            && !isDir.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// Finds the `sbx` binary: explicit path, well-known locations, then the user's login shell PATH.
    public static func locate(customPath: String?) async -> String? {
        if let p = customPath?.trimmingCharacters(in: .whitespaces), !p.isEmpty {
            let expanded = (p as NSString).expandingTildeInPath
            return isExecutable(expanded) ? expanded : nil
        }
        if let hit = candidates.first(where: isExecutable) { return hit }

        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let r = await ProcessRunner.run(executable: shell, args: ["-lc", "command -v sbx"], timeout: 10)
        let path = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n").last.map(String.init) ?? ""
        return r.ok && isExecutable(path) ? path : nil
    }
}
