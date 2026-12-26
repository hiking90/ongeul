import Foundation

/// 앱별 입력 모드를 인메모리로 저장하는 thread-safe 저장소.
final class PerAppModeStore {
    private var store: [String: InputMode] = [:]
    private let lock = NSLock()

    func savedMode(for bundleId: String) -> InputMode? {
        lock.lock()
        defer { lock.unlock() }
        return store[bundleId]
    }

    func saveMode(_ mode: InputMode, for bundleId: String) {
        lock.lock()
        defer { lock.unlock() }
        store[bundleId] = mode
    }
}

/// English Lock 상태를 UserDefaults에 저장하는 저장소.
///
/// 테스트에서 격리된 `UserDefaults(suiteName:)`을 주입할 수 있다.
final class EnglishLockStore {
    private let defaults: UserDefaults
    private let key = "EnglishLockApps"

    /// 저장 형식: [String: String] — bundleId → 잠금 직전 모드 ("korean" / "english").
    /// init에서 한 번 읽고, 변경할 때마다 UserDefaults에 다시 쓴다. `isLocked`는
    /// activateServer와 전환 키마다 호출되므로 매번 UserDefaults dictionary를 bridge하지
    /// 않는다. 이 키를 쓰는 곳은 이 class뿐이다. 실행 중에 밖에서 바꾼 값(`defaults write`)은
    /// 다음 실행부터 반영된다.
    private var locks: [String: String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.locks = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    func isLocked(_ bundleId: String) -> Bool {
        locks[bundleId] != nil
    }

    func addLock(for bundleId: String, previousMode: InputMode) {
        locks[bundleId] = previousMode == .korean ? "korean" : "english"
        defaults.set(locks, forKey: key)
    }

    func removeLock(for bundleId: String) -> InputMode? {
        guard let raw = locks.removeValue(forKey: bundleId) else { return nil }
        defaults.set(locks, forKey: key)
        return raw == "korean" ? .korean : .english
    }
}
