/// 모든 상태 전이의 결과를 하나의 타입으로 표현한다.
/// Coordinator의 State transition 메서드가 반환하며, Controller의 applyEffect()가 소비한다.
struct StateEffect {
    /// 클라이언트에 적용할 엔진 결과 (committed/composing)
    var processResult: ProcessResult? = nil
    /// 모드 변경 여부 (메뉴바 아이콘 동기화용)
    var modeChanged: Bool = false
    /// Lock 오버레이 동작
    var lockOverlay: LockOverlayAction? = nil
    /// activateApp이 미반영 모드를 적용했다 (doc 36). 컨트롤러는 selectMode를 즉시 호출하지
    /// 않고 debounce 경로로 넘긴다.
    var appliedUnsyncedMode: Bool = false

    enum LockOverlayAction {
        case show(locked: Bool)
        case hide
    }
}
