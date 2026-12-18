import Foundation

/// When a phone's session lives, ends or resumes. Kept apart from the networking code so the
/// rules can be unit-tested.
public enum SessionRules {
    /// The Mac ends a session only after hearing nothing at all from the phone (no audio and no
    /// answer to its pings) for this long. Audio alone is not a sign of life: some phones send
    /// nothing while no app is playing.
    public static let silenceLimitNs: UInt64 = 15_000_000_000

    public static func phoneIsGone(lastHeard: UInt64, now: UInt64) -> Bool {
        now &- lastHeard > silenceLimitNs
    }

    /// A HELLO from the phone that already owns the running session picks that session up again
    /// (same id, buffer kept) instead of starting over, so a late ping never cuts the sound.
    public static func helloResumes(_ hello: Hello, activeDevice: Data?, session: UInt32, sampleRate: Double) -> Bool {
        !hello.probe
            && session != 0
            && activeDevice == hello.deviceId
            && Double(hello.sampleRate) == sampleRate
    }
}
