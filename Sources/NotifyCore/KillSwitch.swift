import Foundation

/// Runs Digital Vinav's own stop command. Nothing else is parameterised: fixed script, fixed argument.
public enum KillSwitch {
    public static var script = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".copilot/dv/bin/dv")

    /// Blocks the calling thread for at most `timeout` seconds; callers run it off the main thread.
    public static func stop(timeout: TimeInterval = 10) -> Result<Void, Error> {
        guard FileManager.default.isExecutableFile(atPath: script.path) else {
            return .failure(failure(1, "dv script missing at \(script.path)"))
        }
        let process = Process()
        process.executableURL = script
        process.arguments = ["stop"]
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return .failure(error) }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            return .failure(failure(2, "dv stop timed out after \(Int(timeout)) s"))
        }
        return process.terminationStatus == 0 ? .success(()) :
            .failure(failure(Int(process.terminationStatus), "dv stop exited \(process.terminationStatus)"))
    }

    private static func failure(_ code: Int, _ message: String) -> NSError {
        NSError(domain: "KillSwitch", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
