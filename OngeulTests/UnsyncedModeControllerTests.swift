import XCTest
import InputMethodKit

/// doc 36: 컨트롤러가 세션 종료 시 selectMode를 호출하지 않고 미반영 모드를 보관하는지,
/// 복귀 직후의 setValue가 엔진 모드를 되돌리지 않는지 확인한다.
final class UnsyncedModeControllerTests: XCTestCase {
    private let imim = 0x696D696D
    private let koreanId = "io.github.hiking90.inputmethod.Ongeul"
    private let englishId = "io.github.hiking90.inputmethod.Ongeul.English"
    private let app = "com.test.IMKPoC"  // MockInputClient.bundleIdentifier()
    private let otherApp = "test.unsynced.other"

    private var suiteName: String!
    private var savedCoordinator: InputStateCoordinator!
    private var coordinator: InputStateCoordinator!
    private var controller: OngeulInputController!
    private var client: MockInputClient!
    private let otherSession = NSObject()

    override func setUp() {
        super.setUp()
        suiteName = "UnsyncedModeControllerTests.\(UUID().uuidString)"
        savedCoordinator = OngeulInputController.coordinator
        coordinator = InputStateCoordinator(
            lockStore: EnglishLockStore(defaults: UserDefaults(suiteName: suiteName)!))
        OngeulInputController.coordinator = coordinator
        controller = OngeulInputController()
        client = MockInputClient()
        controller.currentBundleId = app
        _ = coordinator.activateApp(bundleId: app, systemMode: .korean, session: controller)
        XCTAssertEqual(coordinator.mode, .korean)
    }

    override func tearDown() {
        // 보류된 selectMode 타이머를 취소한다. 실행되면 IMKInputController.client()를 호출하는데,
        // IMKServer가 없는 테스트 호스트에서는 그 호출이 SIGSEGV로 끝난다.
        controller.keepPendingSelectModeAsUnsynced()
        OngeulInputController.coordinator = savedCoordinator
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// 전환 키를 누른 상태를 만든다. performToggleFromTap은 client()를 호출해 테스트 호스트에서
    /// 쓸 수 없으므로, 그 함수가 하는 두 가지(엔진 전환, selectMode 보류)를 직접 수행한다.
    private func toggle() {
        _ = coordinator.toggleMode(for: app)
        controller.scheduleSelectMode(coordinator.mode == .english ? englishId : koreanId)
    }

    /// deactivateServer가 보류된 selectMode를 처리하는 부분이다. deactivateServer 전체는
    /// super 호출 때문에 테스트 호스트에서 실행할 수 없다.
    private func deactivate() {
        controller.keepPendingSelectModeAsUnsynced()
        _ = coordinator.deactivate(for: controller.currentBundleId)
    }

    func testDeactivateWithPendingSelectMode_keepsModeInsteadOfFlushing() {
        toggle()
        XCTAssertEqual(coordinator.mode, .english)
        XCTAssertEqual(controller.pendingSelectModeId, englishId)

        deactivate()

        XCTAssertNil(controller.pendingSelectModeId)
        XCTAssertEqual(coordinator.unsyncedMode(session: controller), .english)
    }

    /// 다음 앱의 activateServer가 먼저 도착해 엔진이 이미 그 앱의 모드여도, 보류된 모드를 보관한다.
    func testDeactivateAfterNextAppActivated_keepsPendingModeNotEngineMode() {
        toggle()
        _ = coordinator.activateApp(bundleId: otherApp, systemMode: .korean, session: otherSession)
        XCTAssertEqual(coordinator.mode, .korean)

        deactivate()

        XCTAssertEqual(coordinator.unsyncedMode(session: controller), .english)
    }

    func testDeactivateWithoutPendingSelectMode_keepsNothing() {
        deactivate()

        XCTAssertNil(coordinator.unsyncedMode(session: controller))
    }

    func testSetValueAfterReturn_doesNotRollBackEngineMode() {
        toggle()
        deactivate()
        _ = coordinator.activateApp(bundleId: otherApp, systemMode: .korean, session: otherSession)
        let effect = coordinator.activateApp(bundleId: app, systemMode: .korean, session: controller)
        XCTAssertTrue(effect.appliedUnsyncedMode)

        // 문서의 입력 소스 복원이 전환 전 모드(한글)를 두 번 지정한다.
        controller.setValue(koreanId, forTag: imim, client: client)
        controller.setValue(koreanId, forTag: imim, client: client)

        XCTAssertEqual(coordinator.mode, .english)
        XCTAssertEqual(controller.pendingSelectModeId, englishId, "selectMode는 debounce 경로로 넘긴다")
        XCTAssertTrue(coordinator.tisDirty)
    }

    /// 같은 앱의 다른 문서(다른 컨트롤러)는 미반영 모드를 받지 않고 setValue를 따른다.
    func testOtherControllerOfSameApp_followsSetValue() {
        toggle()
        deactivate()
        let other = OngeulInputController()
        other.currentBundleId = app
        let effect = coordinator.activateApp(bundleId: app, systemMode: .korean, session: other)
        XCTAssertFalse(effect.appliedUnsyncedMode)

        other.setValue(koreanId, forTag: imim, client: client)

        XCTAssertEqual(coordinator.mode, .korean)
        XCTAssertNil(other.pendingSelectModeId)
        XCTAssertEqual(coordinator.unsyncedMode(session: controller), .english)
    }

    /// 전환 직후 사용자가 다른 입력 소스를 골랐다. 보관한 값을 버리고, 복귀한 활성화는 TIS를 따른다.
    func testInputSourceLeftOngeulAfterKeep_clearsAndReturnFollowsSystem() {
        toggle()
        deactivate()

        XCTAssertTrue(coordinator.inputSourceLeftOngeul(frontmostBundleId: app))

        XCTAssertNil(coordinator.unsyncedMode(session: controller))
        let effect = coordinator.activateApp(bundleId: app, systemMode: .korean, session: controller)
        XCTAssertFalse(effect.appliedUnsyncedMode)
        XCTAssertEqual(coordinator.mode, .korean)
    }

    func testSetValueWithoutUnsyncedMode_followsSystem() {
        controller.setValue(englishId, forTag: imim, client: client)

        XCTAssertEqual(coordinator.mode, .english)
        XCTAssertNil(controller.pendingSelectModeId)
    }
}
