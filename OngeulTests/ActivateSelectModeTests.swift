import XCTest

/// activateServer의 selectMode 호출 조건 (issue #28).
final class ActivateSelectModeTests: XCTestCase {

    /// TIS가 Ongeul이 아니면(ABC 등) coordinator 모드와 무관하게 호출하지 않는다.
    /// 앱이 secure input 진입으로 ABC를 고른 직후 selectMode가 나가면 IMK 세션이 끊긴다.
    func testOtherSource_neverSelects() {
        XCTAssertFalse(OngeulInputController.needsSelectModeOnActivate(systemMode: nil, mode: .korean))
        XCTAssertFalse(OngeulInputController.needsSelectModeOnActivate(systemMode: nil, mode: .english))
    }

    /// TIS와 coordinator 모드가 같으면 호출하지 않는다 (Chromium activate 루프 차단).
    func testMatchingMode_doesNotSelect() {
        XCTAssertFalse(OngeulInputController.needsSelectModeOnActivate(systemMode: .korean, mode: .korean))
        XCTAssertFalse(OngeulInputController.needsSelectModeOnActivate(systemMode: .english, mode: .english))
    }

    /// TIS가 Ongeul의 다른 모드를 가리키면 아이콘 동기화를 위해 호출한다.
    func testMismatchedOngeulMode_selects() {
        XCTAssertTrue(OngeulInputController.needsSelectModeOnActivate(systemMode: .english, mode: .korean))
        XCTAssertTrue(OngeulInputController.needsSelectModeOnActivate(systemMode: .korean, mode: .english))
    }
}
