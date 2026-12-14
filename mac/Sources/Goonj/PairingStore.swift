import Foundation

/// The 4-digit pairing code shown on the Mac, and the phones that have typed it.
/// Used from the network queue and the main thread, so every access takes the lock.
final class PairingStore {
    private let defaults = UserDefaults.standard
    private let lock = NSLock()
    private let codeKey = "pairingCode"
    private let phonesKey = "trustedPhones"

    init() {
        lock.lock()
        defer { lock.unlock() }
        if defaults.string(forKey: codeKey)?.count != 4 {
            defaults.set(PairingStore.randomCode(), forKey: codeKey)
        }
    }

    private static func randomCode() -> String {
        String(format: "%04d", Int.random(in: 0...9999))
    }

    var code: String {
        lock.lock()
        defer { lock.unlock() }
        return defaults.string(forKey: codeKey) ?? "0000"
    }

    func newCode() {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(PairingStore.randomCode(), forKey: codeKey)
    }

    func matches(_ code: UInt16) -> Bool {
        String(format: "%04d", Int(code)) == self.code
    }

    func isTrusted(_ deviceId: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let phones = defaults.stringArray(forKey: phonesKey) ?? []
        return phones.contains(PairingStore.hex(deviceId))
    }

    func trust(_ deviceId: Data) {
        lock.lock()
        defer { lock.unlock() }
        var phones = defaults.stringArray(forKey: phonesKey) ?? []
        let id = PairingStore.hex(deviceId)
        if !phones.contains(id) {
            phones.append(id)
            defaults.set(phones, forKey: phonesKey)
        }
    }

    var trustedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return defaults.stringArray(forKey: phonesKey)?.count ?? 0
    }

    func forgetAll() {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: phonesKey)
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
