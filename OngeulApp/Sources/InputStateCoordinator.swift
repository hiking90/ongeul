import os.log

private let log = OSLog(subsystem: "io.github.hiking90.inputmethod.Ongeul", category: "coordinator")

/// 상태 전이 로직 전담. Engine, PerAppModeStore, EnglishLockStore를 소유.
/// UI 의존성 없음. KeyEventTap.currentInputMode 동기화는 CGEvent 레벨의 상태 동기화이므로 여기서 담당.
final class InputStateCoordinator: FocusStealModeController {
    private let engine = HangulEngine()
    private let perAppStore = PerAppModeStore()
    private let lockStore: EnglishLockStore
    private(set) var activeAppBundleId: String?

    /// 테스트는 격리된 `EnglishLockStore`를 주입한다.
    init(lockStore: EnglishLockStore = EnglishLockStore()) {
        self.lockStore = lockStore
    }

    /// TIS dirty 플래그 (doc 34): 엔진 모드가 바뀌었지만 TIS(selectMode)에 아직 반영되지
    /// 않았을 수 있는 상태. dirty 동안 activateApp의 "TIS 우선" 규칙을 스킵해, clientless
    /// flip(또는 selectMode 디바운스 창)에서 TIS가 구 모드로 남아 있어도 방금 한 전환이
    /// 롤백·per-app 영구 덮어쓰기되지 않도록 한다. activateApp에서 systemMode == 엔진 모드가
    /// 관측되면 청산된 것으로 보고 내린다.
    private(set) var tisDirty = false

    /// 미반영 모드 (doc 36): 사용자가 전환했지만 selectMode가 호출되기 전에 세션이 끝난 문서의 모드.
    /// deactivateServer는 세션이 끝난 이유(앱 전환 / 입력 소스 변경)를 알 수 없어 selectMode를
    /// 호출하지 않고 여기에 보관한다. 같은 문서가 다시 활성화되면 이 모드를 엔진에 적용하고,
    /// 뒤따르는 setValue(문서의 입력 소스 복원)가 전환 전 모드를 지정해도 따르지 않는다.
    ///
    /// 문서는 session(컨트롤러 인스턴스)으로 구분한다. IMK는 입력란마다 컨트롤러를 하나 만들고
    /// 포커스와 앱 전환을 거쳐도 같은 인스턴스를 쓴다(측정: Chrome 탭, AppKit 입력란).
    /// bundle ID로 구분하면 같은 앱의 다른 문서가 이 모드를 가져간다.
    private struct UnsyncedMode {
        let mode: InputMode
        let bundleId: String
        /// 보관한 session. 해제된 뒤 같은 주소에 다른 객체가 생기면 nil이므로 일치하지 않는다.
        weak var owner: AnyObject?
        /// 처음 activateApp에 적용된 시각. nil이면 아직 적용되지 않았다.
        var appliedAt: Date?
    }
    private var unsyncedModes: [ObjectIdentifier: UnsyncedMode] = [:]

    /// 마지막으로 activateApp을 호출한 session.
    private weak var activeSession: AnyObject?

    /// 미반영 모드를 적용한 뒤 setValue의 지정을 따르지 않는 시간. 문서의 입력 소스 복원은
    /// 복귀 후 30ms 안에 setValue를 1~5회 보낸다(측정). 이 시간이 지난 setValue는 사용자가
    /// 메뉴 막대에서 모드를 바꾼 것일 수 있으므로 따른다.
    static let unsyncedWindow: TimeInterval = 1.0

    // MARK: - Read-only

    var mode: InputMode { engine.getMode() }

    /// FocusStealModeController 채택. `mode`의 alias.
    var currentMode: InputMode { engine.getMode() }

    /// 보관 중인 미반영 모드. 로그와 테스트용.
    func unsyncedMode(session: AnyObject?) -> InputMode? {
        unsyncedEntry(for: session)?.mode
    }

    private func unsyncedEntry(for session: AnyObject?) -> UnsyncedMode? {
        guard let session else { return nil }
        let key = ObjectIdentifier(session)
        guard let entry = unsyncedModes[key] else { return nil }
        guard entry.owner === session else {
            unsyncedModes[key] = nil  // 해제된 session이 쓰던 주소다
            return nil
        }
        return entry
    }

    private func clearUnsyncedMode(for session: AnyObject?) {
        guard let session else { return }
        unsyncedModes[ObjectIdentifier(session)] = nil
    }

    /// 앱별로 저장된 모드. 테스트용.
    func savedAppMode(for bundleId: String) -> InputMode? {
        perAppStore.savedMode(for: bundleId)
    }

    func isLocked(_ bundleId: String?) -> Bool {
        guard let bundleId else { return false }
        return lockStore.isLocked(bundleId)
    }

    // MARK: - Engine passthrough
    // SAFETY: 아래 메서드들은 모드/스토어 부수효과 없음.
    // 향후 모드 변경이 수반되는 로직이 필요하면 passthrough가 아닌
    // State transition 메서드로 승격해야 한다.

    func processKey(key: String) -> ProcessResult { engine.processKey(key: key) }
    func backspace() -> ProcessResult { engine.backspace() }
    func flush() -> ProcessResult { engine.flush() }

    // MARK: - Private: 모드 변경 + KeyEventTap / CapsLock LED 동기화

    /// 모드 변경 + KeyEventTap 동기화 + CapsLock LED 동기화.
    ///
    /// - KeyEventTap은 CGEvent 레벨에서 현재 모드를 참조하므로(Control+[ 필터링, keyBuffer 기록),
    ///   모든 모드 변경 시 반드시 동기화해야 한다.
    /// - LED는 **CGEventTap 폴백 모드에서만** 모드에 동기화 (doc 30 SET 의미론, LED ON = 한글).
    ///   HID 모드(toggleAuthority/realLockOn)에서는 LED가 *본연 CapsLock 활성 여부* 만을
    ///   가리킴 (macOS 표준 의미 + 사용자 멘탈 모델 일치). 모드 indicator는 메뉴바 아이콘이 담당.
    /// - `syncCapsLock: false`는 CapsLock 누름 자체가 모드 변경을 일으킨 경로에서 사용:
    ///   하드웨어가 이미 LED를 변경했으므로 재설정은 echo만 만듦 (shouldHandle이 걸러내긴 하지만 불필요).
    private func setMode(_ mode: InputMode, syncCapsLock: Bool = true) {
        // 실제 모드가 바뀔 때만 TIS dirty — no-op set(같은 모드 재설정)에 dirty를 세우면
        // 정상 상태에서 "메뉴바 직접 전환" 감지(activateApp 우선순위 1)가 영구 무력화된다.
        if engine.getMode() != mode { tisDirty = true }
        engine.setMode(mode: mode)
        KeyEventTap.currentInputMode = mode
        if syncCapsLock
            && KeyEventTap.toggleKey == .capsLock
            && CapsLockHIDMonitor.shared.mode == .cgEventTapAuthority {
            CapsLockSync.setState(mode == .korean)
        }
    }

    /// `engine.toggleMode()` 직접 호출 경로(다른 전환 키, IMK fallback, HID 짧은 탭 등).
    /// setMode를 거치지 않으므로 KeyEventTap·CapsLock LED 동기화를 직접 수행.
    /// LED 동기화 규칙은 `setMode`와 동일 — HID 모드에선 LED를 건드리지 않음.
    private func toggleEngineMode() -> ProcessResult {
        let result = engine.toggleMode()
        let mode = engine.getMode()
        tisDirty = true  // toggle은 항상 모드 변경
        KeyEventTap.currentInputMode = mode
        if KeyEventTap.toggleKey == .capsLock
            && CapsLockHIDMonitor.shared.mode == .cgEventTapAuthority {
            CapsLockSync.setState(mode == .korean)
        }
        return result
    }

    // MARK: - Layout loading

    /// 레이아웃 로드. 초기 로드 시 영문 모드 설정, 재로드 시 조합 flush.
    func loadLayout(json: String, isInitialLoad: Bool) throws -> ProcessResult? {
        let flushResult = isInitialLoad ? nil : engine.flush()
        try engine.loadLayout(json: json)
        if isInitialLoad { setMode(.english) }
        return flushResult
    }

    // MARK: - State transitions

    /// 앱 활성화: 모드 복원, Lock 체크, 앱 전환 감지를 일괄 처리.
    /// `systemMode`: 현재 macOS TIS가 가리키는 Ongeul 모드 (있다면). 메뉴바에서 사용자가
    /// 직접 전환한 경우 TIS와 엔진 모드가 다르므로, 이때는 TIS를 우선하여 per-app 기본값이
    /// 사용자 선택을 덮어쓰지 않도록 한다.
    /// `session`: 호출한 컨트롤러 인스턴스. 미반영 모드(doc 36)를 문서별로 구분하는 데 쓴다.
    func activateApp(
        bundleId: String, systemMode: InputMode? = nil, session: AnyObject? = nil, now: Date = Date()
    ) -> StateEffect {
        let isAppSwitch = (bundleId != activeAppBundleId)
        defer {
            activeAppBundleId = bundleId
            activeSession = session
        }

        // 앱 전환 시 이전 앱의 상태 초기화.
        // Phase 1: reset()은 오토마타 flush만 수행. deactivateServer가 이미 flush했으므로 실질적으로 no-op.
        // Phase 3: reset()에 detector 리셋이 추가되면, 이전 앱의 키 시퀀스를 무효화하는 역할을 한다.
        if isAppSwitch { engine.reset() }

        // English Lock 우선
        if lockStore.isLocked(bundleId) {
            clearUnsyncedMode(for: session)  // 잠긴 앱의 모드는 항상 영문이다 (doc 36)
            setMode(.english)
            if systemMode == .english { tisDirty = false }  // TIS 동기 관측 (doc 34)
            return StateEffect(
                lockOverlay: isAppSwitch ? .show(locked: true) : nil
            )
        }

        // 미반영 모드 (doc 36). 이미 한 번 적용했고 window가 지났으면 버린다. 다시 적용하면
        // 그 사이에 일어난 모드 변경(메뉴 막대 등)을 되돌린다.
        var unsynced: InputMode?
        if let session, var entry = unsyncedEntry(for: session) {
            if let appliedAt = entry.appliedAt, now.timeIntervalSince(appliedAt) >= Self.unsyncedWindow {
                clearUnsyncedMode(for: session)
            } else {
                if entry.appliedAt == nil { entry.appliedAt = now }
                unsyncedModes[ObjectIdentifier(session)] = entry
                unsynced = entry.mode
            }
        }

        // 모드 결정 우선순위:
        // 0. 미반영 모드 (doc 36) → 이 문서의 세션이 끝나기 전에 사용자가 전환한 모드.
        // 1. systemMode가 현재 엔진 모드와 다르면 → 사용자가 메뉴바에서 직접 전환. TIS 우선.
        //    단 tisDirty 동안은 스킵 (doc 34): 엔진이 flip됐지만 selectMode가 아직 TIS에
        //    반영되지 않은 상태라, 이 mismatch는 사용자 행위가 아니다. 스킵하지 않으면
        //    방금 한 전환이 구 모드로 롤백되고 아래 saveMode가 per-app에 영구 기록한다.
        // 2. per-app 저장 모드 → 앱별 기억 복원.
        // 3. systemMode (fallback) → 최초 활성화 시 TIS 따름.
        // 4. .english (최종 기본값).
        let mode: InputMode
        if let unsynced {
            mode = unsynced
        } else if !tisDirty, let systemMode, systemMode != engine.getMode() {
            mode = systemMode
        } else if let stored = perAppStore.savedMode(for: bundleId) {
            mode = stored
        } else if let systemMode {
            mode = systemMode
        } else {
            mode = .english
        }
        // 같은 앱 재활성화(!isAppSwitch)에서 한→영 전환 시 조합 중 텍스트를 보존한다.
        // set_mode는 한→영 시 조합을 폐기하므로(lib.rs 계약), 호출 전에 flush해 그
        // committed를 StateEffect로 전달 → applyEffect가 현재(같은) client에 삽입한다.
        // 앱 전환 시엔 위 reset()이 이미 버퍼를 비웠고 다른 client이므로 보존하지 않는다.
        let flushResult = (!isAppSwitch && engine.getMode() == .korean && mode == .english)
            ? engine.flush() : nil
        setMode(mode)
        // TIS가 최종 결정 모드와 일치하면 동기화 관측 → dirty 청산 (doc 34).
        // rule 1로 TIS를 채택한 경우도 여기서 자연히 청산된다.
        if systemMode == mode {
            tisDirty = false
        } else if unsynced != nil {
            // 엔진을 미반영 모드로 유지했고 TIS는 아직 다르다. setMode는 모드가 실제로 바뀔 때만
            // dirty를 세우므로 여기서 직접 세운다.
            tisDirty = true
        }
        perAppStore.saveMode(mode, for: bundleId)

        // 앱 전환 시 이전 앱과 모드가 다르면 아이콘 동기화
        let prevMode = isAppSwitch
            ? activeAppBundleId.flatMap { perAppStore.savedMode(for: $0) }
            : nil
        let modeChanged = prevMode != nil && prevMode != mode

        return StateEffect(
            processResult: flushResult,
            modeChanged: modeChanged,
            lockOverlay: isAppSwitch ? .hide : nil,
            appliedUnsyncedMode: unsynced != nil
        )
    }

    /// 한/영 전환. Lock 상태면 nil 반환 (구조적 가드).
    func toggleMode(for bundleId: String?) -> StateEffect? {
        if isLocked(bundleId) { return nil }

        let result = toggleEngineMode()
        let newMode = engine.getMode()
        if let bundleId {
            perAppStore.saveMode(newMode, for: bundleId)
        }
        clearUnsyncedMode(for: activeSession)  // 새 전환이 미반영 모드를 대체한다 (doc 36)

        return StateEffect(processResult: result, modeChanged: true)
    }

    /// CapsLock 누름에 의한 모드 SET (doc 30 SET 의미론).
    ///
    /// 사용자가 CapsLock을 누른 시점에는 macOS 하드웨어가 이미 alpha-lock 상태를 토글했으므로,
    /// 그 결과 상태를 입력 모드에 그대로 반영(LED ON=한글, LED OFF=영문)한다.
    /// `syncCapsLock: false`로 호출 — 하드웨어가 이미 변경한 LED를 우리가 다시 set 하는
    /// 불필요한 echo를 피한다 (`CapsLockSync.shouldHandle()`이 막아주긴 하지만 호출 자체 회피).
    ///
    /// Lock 상태면 nil 반환 (구조적 가드).
    func setModeFromCapsLockPress(korean: Bool, for bundleId: String?) -> StateEffect? {
        if isLocked(bundleId) { return nil }
        let newMode: InputMode = korean ? .korean : .english
        // 한글 → 영문 전환 시 조합 중인 한글 flush
        let flushResult = (engine.getMode() == .korean && newMode != .korean) ? engine.flush() : nil
        setMode(newMode, syncCapsLock: false)
        if let bundleId {
            perAppStore.saveMode(newMode, for: bundleId)
        }
        clearUnsyncedMode(for: activeSession)
        return StateEffect(processResult: flushResult, modeChanged: true)
    }

    /// English Lock 토글
    func toggleLock(for bundleId: String) -> StateEffect {
        // 그 앱의 모든 문서가 대상이다. 잠금을 풀기 전에 보관한 값을 다시 쓰지 않는다.
        unsyncedModes = unsyncedModes.filter { $0.value.bundleId != bundleId }
        if lockStore.isLocked(bundleId) {
            // 해제: 저장된 이전 모드 복원 + detector 리셋
            let previousMode = lockStore.removeLock(for: bundleId) ?? .korean
            setMode(previousMode)
            engine.reset()  // 잠금 중 쌓인 detector 키 시퀀스 무효화
            perAppStore.saveMode(previousMode, for: bundleId)
            return StateEffect(lockOverlay: .show(locked: false))
        } else {
            // 잠금: 현재 모드 저장 -> 영어 강제
            let currentMode = engine.getMode()
            lockStore.addLock(for: bundleId, previousMode: currentMode)
            let flushResult = (currentMode == .korean) ? engine.flush() : nil
            setMode(.english)
            return StateEffect(
                processResult: flushResult,
                lockOverlay: .show(locked: true)
            )
        }
    }

    /// 본연 CapsLock 세션 종료 시 엔진 모드만 복원 (doc 32 §10).
    /// `deactivateServer`에서 호출 — 이후 `deactivate(for:)`가 복원된 모드를 per-app store에 저장한다.
    /// LED는 HID 게이트(`mode != .cgEventTapAuthority`)로 건드리지 않음.
    func restoreModeAfterRealLock(_ mode: InputMode) {
        setMode(mode, syncCapsLock: false)
    }

    /// 시스템이 엔진과 같은 모드를 알려 왔을 때 호출 — TIS 동기 관측이므로 dirty를 청산한다 (doc 34).
    /// 청산하지 않으면 다음 activateServer가 stale한 dirty를 보고 TIS를 무시한다.
    func markTisSynced() {
        tisDirty = false
    }

    // MARK: - 미반영 모드 (doc 36)

    /// deactivateServer: selectMode가 보류된 채 세션이 끝났다. 보류된 모드를 보관한다.
    ///
    /// `mode`는 보류된 modeId에서 얻은 값이어야 한다. 다음 앱의 activateServer가 이
    /// deactivateServer보다 먼저 도착하면 `self.mode`는 이미 다음 앱의 모드다.
    ///
    /// 보관한 뒤에는 dirty를 내린다. 반영되지 않은 전환은 이제 이 session의 항목이 나타내고,
    /// dirty를 세워 두면 다음에 활성화되는 문서(같은 앱의 다른 탭 포함)가 TIS 우선 규칙을
    /// 건너뛰고 앱별 저장 모드, 곧 방금 전환한 모드를 받는다. 다른 session이 이미 활성화된
    /// 뒤라면 dirty는 그 session의 상태이므로 건드리지 않는다.
    func keepUnsyncedMode(_ mode: InputMode, for bundleId: String, session: AnyObject) {
        guard !lockStore.isLocked(bundleId) else { return }
        unsyncedModes = unsyncedModes.filter { $0.value.owner != nil }  // 해제된 session 정리
        unsyncedModes[ObjectIdentifier(session)] = UnsyncedMode(
            mode: mode, bundleId: bundleId, owner: session, appliedAt: nil)
        if activeSession === session { tisDirty = false }
    }

    enum ExternalModeDecision: Equatable {
        /// 시스템이 지정한 모드를 따른다 (기존 동작).
        case follow
        /// 엔진을 미반영 모드로 유지한다. 호출자는 selectMode를 debounce 경로로 넘긴다.
        case keepEngine(InputMode)
    }

    /// setValue: 시스템이 지정한 모드를 따를지 판정한다.
    ///
    /// 미반영 모드를 적용한 뒤 window 안에 다른 모드가 지정되면 문서의 입력 소스 복원으로 보고
    /// 따르지 않는다. 복원은 setValue를 여러 번 보내므로 window 동안 미반영 모드를 지우지 않는다.
    func decideExternalMode(
        _ target: InputMode, session: AnyObject?, now: Date = Date()
    ) -> ExternalModeDecision {
        guard let entry = unsyncedEntry(for: session) else { return .follow }
        // 아직 activateApp에 적용되지 않았다. 이 setValue는 그 문서의 복귀와 무관하다.
        guard let appliedAt = entry.appliedAt else { return .follow }
        guard now.timeIntervalSince(appliedAt) < Self.unsyncedWindow else {
            clearUnsyncedMode(for: session)
            return .follow
        }
        guard target != entry.mode else { return .follow }
        if engine.getMode() != entry.mode { setMode(entry.mode) }
        tisDirty = true
        return .keepEngine(entry.mode)
    }

    /// debounce된 selectMode가 호출됐다. TIS 반영이 끝났으므로 미반영 모드를 지운다.
    func unsyncedModeDidSync(session: AnyObject?) {
        clearUnsyncedMode(for: session)
    }

    /// TIS 변경 알림에서 현재 입력 소스가 Ongeul이 아닐 때 호출한다.
    ///
    /// 맨 앞 앱이 마지막으로 활성화된 앱과 같으면 사용자가 그 앱에서 입력 소스를 바꾼 것이다.
    /// 마지막으로 활성화된 session의 미반영 모드를 버리고 dirty를 내린다. 엔진이 전환한 모드를
    /// 반영할 대상이 없다. 같은 앱 안에서 다른 입력 소스를 쓰는 문서로 옮긴 경우도 이 조건에
    /// 해당해 떠난 문서의 값을 버린다. 두 경우를 구분할 신호가 없다.
    /// 맨 앞 앱이 다르면 앱 전환이다(옮겨 간 앱의 문서가 다른 입력 소스를 쓴다). 떠난 앱의
    /// 미반영 모드는 복귀 때 써야 하므로 그대로 둔다.
    ///
    /// client의 bundle ID가 맨 앞 앱과 다른 경우(시스템 대화상자처럼 다른 프로세스가 입력란을
    /// 그리는 경우)에는 조건이 성립하지 않아 아무것도 지우지 않는다. 그때는 복귀 시 엔진이
    /// 전환한 모드를 유지하고 debounce된 selectMode가 TIS를 맞춘다.
    ///
    /// - Returns: 상태를 정리했으면 true. 로그용.
    @discardableResult
    func inputSourceLeftOngeul(frontmostBundleId: String?) -> Bool {
        guard let frontmostBundleId, frontmostBundleId == activeAppBundleId else { return false }
        let hadState = tisDirty || unsyncedEntry(for: activeSession) != nil
        clearUnsyncedMode(for: activeSession)
        tisDirty = false
        return hadState
    }

    /// 시스템 발 모드 변경 (setValue:forTag:client: 경유).
    /// UI/아이콘은 이미 시스템이 변경했으므로 내부 상태만 동기화.
    /// flush 결과를 반환하여 호출자가 client에 적용할 수 있도록 한다.
    func setModeFromExternal(_ mode: InputMode, for bundleId: String?) -> ProcessResult? {
        let flushResult = (self.mode == .korean) ? engine.flush() : nil
        setMode(mode)
        tisDirty = false  // 시스템(TIS) 발 변경 → 엔진이 방금 TIS에 맞춰졌으므로 동기 상태 (doc 34)
        if let bundleId { perAppStore.saveMode(mode, for: bundleId) }
        return flushResult
    }

    /// ESC -> 영문 전환. 설정 비활성화 또는 이미 영문이면 nil.
    func escapeToEnglish(for bundleId: String?, enabled: Bool) -> StateEffect? {
        guard enabled, engine.getMode() == .korean else { return nil }
        setMode(.english)
        if let bundleId {
            perAppStore.saveMode(.english, for: bundleId)
        }
        clearUnsyncedMode(for: activeSession)
        return StateEffect(modeChanged: true)
    }

    /// Focus-steal correction: 한글 모드 강제 + flush.
    /// activateApp이 복원한 모드와 무관하게 한글 모드를 강제한다.
    /// correctFocusSteal에서만 호출되며, 버퍼된 키를 한글로 리플레이하기 위한 전제 조건.
    ///
    /// perAppStore는 의도적으로 갱신하지 않는다: focus-steal은 *일시적* 보정이며,
    /// 사용자의 명시적 의도(토글/메뉴바/외부 변경/비활성화 시 저장)와 구분되어야 한다.
    /// 사용자가 그 앱을 한글 기본으로 쓰고자 한다면 다른 경로(토글 등)에서 학습된다.
    func forceKoreanForReplay() -> ProcessResult {
        let flushResult = engine.flush()
        setMode(.korean)
        return flushResult
    }

    /// 비활성화: 모드 저장 + flush. 호출자가 Chromium 여부에 따라 적용 결정.
    ///
    /// 다음 앱의 activateServer가 먼저 도착한 경우(`bundleId != activeAppBundleId`)에는 모드를
    /// 저장하지 않는다. 그 시점의 엔진 모드는 다음 앱의 것이다. 떠나는 앱의 모드는 전환 시점에
    /// 이미 저장됐다 (doc 36).
    func deactivate(for bundleId: String?) -> ProcessResult {
        if let bundleId, bundleId == activeAppBundleId {
            perAppStore.saveMode(engine.getMode(), for: bundleId)
        }
        return engine.flush()
    }
}
