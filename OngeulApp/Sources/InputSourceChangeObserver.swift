import Cocoa
import os.log

private let log = OSLog(subsystem: "io.github.hiking90.inputmethod.Ongeul", category: "input")

/// TIS 입력 소스 변경 알림을 받아, 입력 소스가 Ongeul을 벗어났음을 coordinator에 알린다 (doc 36).
///
/// deactivateServer는 세션이 끝난 이유를 알 수 없어 보류된 모드를 미반영 모드로 보관한다.
/// 이유가 입력 소스 변경이었다면 그 값은 쓸 곳이 없다. 이 알림이 deactivateServer보다
/// 1~55ms 늦게 도착하므로(측정), 여기서 사후에 버린다.
///
/// InputSourceLock도 같은 알림을 받지만 합치지 않았다. InputSourceLock의 observer는 사용자가
/// 그 기능을 켰을 때만 등록되고, Ongeul로 되돌리는 처리와 App Nap 방지를 함께 수행한다.
/// 이 observer는 항상 등록되고 상태만 정리한다.
///
/// 알림을 놓쳐도 상태는 수렴한다. 미반영 모드가 남은 채 Ongeul로 복귀하면 엔진은 전환한
/// 모드를 유지하고, debounce된 selectMode가 TIS를 맞춘다.
final class InputSourceChangeObserver: NSObject {
    static let shared = InputSourceChangeObserver()

    private var isObserving = false

    private override init() {
        super.init()
    }

    func start() {
        guard !isObserving else { return }
        isObserving = true
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(inputSourceChanged),
            name: .init("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
    }

    @objc private func inputSourceChanged() {
        guard !OngeulInputController.isOngeulActiveInputSource() else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if OngeulInputController.coordinator.inputSourceLeftOngeul(frontmostBundleId: frontmost) {
            os_log("inputSourceChanged: left Ongeul — unsynced cleared (%{public}@)",
                   log: log, type: .default, frontmost ?? "nil")
        }
    }
}
