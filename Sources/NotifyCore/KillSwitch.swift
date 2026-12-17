import Foundation

/// Runs Digital Vinav's own stop command. Nothing else is parameterised: fixed script, fixed argument.
public enum KillSwitch {
    public static var script = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".copilot/dv/bin/dv")

    public static func stop() -> Result<Void, Error> {
        guard FileManager.default.isExecutableFile(atPath: script.path) else {
            return .failure(NSError(domain: "KillSwitch", code: 1, userInfo: [NSLocalizedDescriptionKey: "dv script missing at \(script.path)"]))
        }
        let process = Process()
        process.executableURL = script
        process.arguments = ["stop"]
        do { try process.run() } catch { return .failure(error) }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? .success(()) :
            .failure(NSError(domain: "KillSwitch", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "dv stop exited \(process.terminationStatus)"]))
    }
}
