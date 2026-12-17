import Foundation

/// The phone facts other local tools may read (currently only the timezone for quiet hours).
public enum PhoneState {
    public static var file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Notify/phone.json")

    public static func write(timezone: String, now: Date = Date()) {
        let payload: [String: Any] = ["timezone": timezone, "updatedAt": ISO8601DateFormatter().string(from: now)]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
