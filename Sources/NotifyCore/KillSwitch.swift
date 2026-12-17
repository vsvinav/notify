import Foundation

/// Runs the persona's own stop command. Fixed path per slug, no arguments.
public enum KillSwitch {
    public static var personasDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Notify/personas")

    public static func command(persona: String) -> URL {
        personasDirectory.appendingPathComponent(persona).appendingPathComponent("stop")
    }

    public static func isAvailable(persona: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: command(persona: persona).path)
    }

    /// Blocks the calling thread for at most `timeout` seconds; callers run it off the main thread.
    public static func stop(persona: String, timeout: TimeInterval = 10) -> Result<Void, Error> {
        let script = command(persona: persona)
        guard isAvailable(persona: persona) else {
            return .failure(failure(1, "no stop command at \(script.path)"))
        }
        let process = Process()
        process.executableURL = script
        process.arguments = []
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return .failure(error) }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return .failure(failure(2, "stop command timed out after \(Int(timeout)) s"))
        }
        return process.terminationStatus == 0 ? .success(()) :
            .failure(failure(Int(process.terminationStatus), "stop command exited \(process.terminationStatus)"))
    }

    private static func failure(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "KillSwitch", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
