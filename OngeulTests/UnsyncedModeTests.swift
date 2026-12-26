import XCTest

/// doc 36: selectMode가 보류된 채 세션이 끝난 앱의 모드(미반영 모드)를 보관하고,
/// 같은 앱이 다시 활성화되면 그 모드를 유지하는 coordinator 동작.
final class UnsyncedModeTests: XCTestCase {
    private let appA = "test.unsynced.a"
    private let appB = "test.unsynced.b"
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private var suiteName: String!
    private var coordinator: InputStateCoordinator!

    override func setUp() {
        super.setUp()
        suiteName = "UnsyncedModeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        coordinator = InputStateCoordinator(lockStore: EnglishLockStore(defaults: defaults))
    }

    override func tearDown() {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        coordinator = nil
        super.tearDown()
    }

    /// appA에서 한글 → 영문으로 전환하고, selectMode가 호출되기 전에 appB로 옮긴 상태를 만든다.
    /// TIS(systemMode)는 계속 한글이다.
    private func toggleInAThenLeaveToB() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        XCTAssertEqual(coordinator.mode, .korean)
        _ = coordinator.toggleMode(for: appA)
        XCTAssertEqual(coordinator.mode, .english)
        coordinator.keepUnsyncedMode(.english, for: appA)
        _ = coordinator.deactivate(for: appA)
        _ = coordinator.activateApp(bundleId: appB, systemMode: .korean, now: t0)
        XCTAssertEqual(coordinator.mode, .korean)
    }

    func testReactivation_appliesUnsyncedModeOverSystemMode() {
        toggleInAThenLeaveToB()

        let effect = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)

        XCTAssertEqual(coordinator.mode, .english)
        XCTAssertTrue(effect.appliedUnsyncedMode)
        XCTAssertTrue(coordinator.tisDirty, "TIS는 아직 한글이므로 dirty여야 한다")
    }

    func testReactivation_systemModeAlreadyMatches_clearsDirty() {
        toggleInAThenLeaveToB()

        _ = coordinator.activateApp(bundleId: appA, systemMode: .english, now: t0 + 2)

        XCTAssertEqual(coordinator.mode, .english)
        XCTAssertFalse(coordinator.tisDirty)
    }

    /// 문서의 입력 소스 복원은 setValue를 여러 번 보낸다. 첫 판정에서 미반영 모드를 지우면
    /// 두 번째 setValue가 엔진을 전환 전 모드로 되돌린다.
    func testExternalModeWithinWindow_keepsEngineRepeatedly() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)

        for offset in [0.001, 0.002, 0.03] {
            XCTAssertEqual(
                coordinator.decideExternalMode(.korean, for: appA, now: t0 + 2 + offset),
                .keepEngine(.english))
        }
        XCTAssertEqual(coordinator.mode, .english)
        XCTAssertTrue(coordinator.tisDirty)
    }

    func testExternalModeWithinWindow_sameMode_follows() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)

        XCTAssertEqual(coordinator.decideExternalMode(.english, for: appA, now: t0 + 2.01), .follow)
        XCTAssertEqual(coordinator.unsyncedMode(for: appA), .english, "window 동안은 지우지 않는다")
    }

    func testExternalModeAfterWindow_followsAndClears() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)

        let decision = coordinator.decideExternalMode(
            .korean, for: appA, now: t0 + 2 + InputStateCoordinator.unsyncedWindow)

        XCTAssertEqual(decision, .follow)
        XCTAssertNil(coordinator.unsyncedMode(for: appA))
    }

    /// 아직 그 앱이 다시 활성화되지 않았으면, 도착한 setValue는 복귀와 무관하다.
    func testExternalModeBeforeReactivation_followsAndKeepsEntry() {
        toggleInAThenLeaveToB()

        XCTAssertEqual(coordinator.decideExternalMode(.korean, for: appA, now: t0 + 1), .follow)
        XCTAssertEqual(coordinator.unsyncedMode(for: appA), .english)
    }

    func testExternalModeWithoutEntry_follows() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        XCTAssertEqual(coordinator.decideExternalMode(.english, for: appA, now: t0), .follow)
        XCTAssertEqual(coordinator.decideExternalMode(.english, for: nil, now: t0), .follow)
    }

    func testUserToggle_clearsUnsyncedMode() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)

        _ = coordinator.toggleMode(for: appA)

        XCTAssertNil(coordinator.unsyncedMode(for: appA))
        XCTAssertEqual(coordinator.decideExternalMode(.english, for: appA, now: t0 + 2.1), .follow)
    }

    func testDidSync_clearsUnsyncedMode() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)

        coordinator.unsyncedModeDidSync(for: appA)

        XCTAssertNil(coordinator.unsyncedMode(for: appA))
    }

    /// 이미 적용한 미반영 모드는 window가 지난 뒤의 다음 활성화에서 다시 적용하지 않는다.
    /// 다시 적용하면 그 사이에 사용자가 메뉴 막대에서 고른 모드를 되돌린다.
    func testAppliedEntry_notReappliedAfterWindow() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)
        XCTAssertEqual(coordinator.mode, .english)
        // window가 지난 뒤 사용자가 메뉴 막대에서 한글을 골랐다.
        XCTAssertEqual(coordinator.decideExternalMode(.korean, for: appA, now: t0 + 4), .follow)
        _ = coordinator.setModeFromExternal(.korean, for: appA)
        // decideExternalMode가 지우지 않은 경우를 재현하기 위해 다시 보관하지는 않는다.
        _ = coordinator.deactivate(for: appA)
        _ = coordinator.activateApp(bundleId: appB, systemMode: .korean, now: t0 + 5)

        let effect = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 6)

        XCTAssertFalse(effect.appliedUnsyncedMode)
        XCTAssertEqual(coordinator.mode, .korean)
    }

    /// setValue가 한 번도 오지 않은 채(문서별 입력 소스가 꺼진 설정 등) window가 지나도,
    /// 다음 활성화는 이미 쓴 값을 버린다.
    func testAppliedEntry_expiresOnNextActivationWithoutSetValue() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)
        _ = coordinator.setModeFromExternal(.korean, for: appA)
        _ = coordinator.deactivate(for: appA)
        _ = coordinator.activateApp(bundleId: appB, systemMode: .korean, now: t0 + 5)

        let effect = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 6)

        XCTAssertFalse(effect.appliedUnsyncedMode)
        XCTAssertNil(coordinator.unsyncedMode(for: appA))
        XCTAssertEqual(coordinator.mode, .korean)
    }

    /// 세션이 window 안에 다시 만들어지면(복귀와 동시에 키가 도착한 경우) 같은 값을 다시 적용한다.
    func testAppliedEntry_reappliedWithinWindow() {
        toggleInAThenLeaveToB()
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)
        _ = coordinator.deactivate(for: appA)

        let effect = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2.01)

        XCTAssertTrue(effect.appliedUnsyncedMode)
        XCTAssertEqual(coordinator.mode, .english)
    }

    func testInputSourceLeftOngeul_sameFrontApp_clearsEntryAndDirty() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        _ = coordinator.toggleMode(for: appA)
        coordinator.keepUnsyncedMode(.english, for: appA)
        coordinator.keepUnsyncedMode(.korean, for: appB)
        XCTAssertTrue(coordinator.tisDirty)

        XCTAssertTrue(coordinator.inputSourceLeftOngeul(frontmostBundleId: appA))
        XCTAssertFalse(coordinator.inputSourceLeftOngeul(frontmostBundleId: appA), "정리할 것이 없으면 false")

        XCTAssertNil(coordinator.unsyncedMode(for: appA))
        XCTAssertEqual(coordinator.unsyncedMode(for: appB), .korean, "다른 앱의 값은 남는다")
        XCTAssertFalse(coordinator.tisDirty)
    }

    /// 옮겨 간 앱의 문서가 다른 입력 소스를 쓰는 경우다. 떠난 앱의 값은 복귀 때 써야 한다.
    func testInputSourceLeftOngeul_otherFrontApp_keepsEntryAndDirty() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        _ = coordinator.toggleMode(for: appA)
        coordinator.keepUnsyncedMode(.english, for: appA)

        XCTAssertFalse(coordinator.inputSourceLeftOngeul(frontmostBundleId: appB))
        XCTAssertFalse(coordinator.inputSourceLeftOngeul(frontmostBundleId: nil))

        XCTAssertEqual(coordinator.unsyncedMode(for: appA), .english)
        XCTAssertTrue(coordinator.tisDirty)
    }

    func testLockedApp_doesNotKeepAndActivatesEnglish() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        _ = coordinator.toggleLock(for: appA)
        XCTAssertTrue(coordinator.isLocked(appA))

        coordinator.keepUnsyncedMode(.korean, for: appA)
        XCTAssertNil(coordinator.unsyncedMode(for: appA))

        _ = coordinator.activateApp(bundleId: appB, systemMode: .korean, now: t0 + 1)
        let effect = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0 + 2)
        XCTAssertEqual(coordinator.mode, .english)
        XCTAssertFalse(effect.appliedUnsyncedMode)
    }

    func testToggleLock_clearsUnsyncedMode() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        _ = coordinator.toggleMode(for: appA)
        coordinator.keepUnsyncedMode(.english, for: appA)

        _ = coordinator.toggleLock(for: appA)

        XCTAssertNil(coordinator.unsyncedMode(for: appA))
    }

    /// 다음 앱의 activateServer가 떠나는 앱의 deactivateServer보다 먼저 도착하는 경우다
    /// (Notes → VSCode에서 관측). 엔진은 이미 다음 앱의 모드이므로 저장하면 안 된다.
    func testDeactivateAfterNextActivation_keepsLeavingAppsSavedMode() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        _ = coordinator.toggleMode(for: appA)
        XCTAssertEqual(coordinator.savedAppMode(for: appA), .english)

        _ = coordinator.activateApp(bundleId: appB, systemMode: .korean, now: t0 + 0.5)
        XCTAssertEqual(coordinator.mode, .korean)
        _ = coordinator.deactivate(for: appA)

        XCTAssertEqual(coordinator.savedAppMode(for: appA), .english)
    }

    func testDeactivateOfActiveApp_savesEngineMode() {
        _ = coordinator.activateApp(bundleId: appA, systemMode: .korean, now: t0)
        _ = coordinator.restoreModeAfterRealLock(.english)

        _ = coordinator.deactivate(for: appA)

        XCTAssertEqual(coordinator.savedAppMode(for: appA), .english)
    }
}
