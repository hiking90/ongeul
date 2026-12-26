import Cocoa
import InputMethodKit
import Carbon
import IOKit.hid
import ApplicationServices
import os.log

private let log = OSLog(subsystem: "io.github.hiking90.inputmethod.Ongeul", category: "input")

// MARK: - System Settings Deep Links

/// 시스템 설정의 Privacy 페인 딥링크.
/// macOS 13+에서 `x-apple.systempreferences:` URL scheme으로 특정 페인까지 이동.
private enum PrivacyPane: String {
    case inputMonitoring = "Privacy_ListenEvent"
    case accessibility   = "Privacy_Accessibility"

    func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// CapsLock HID 모드에 필요한 권한 조회 (프롬프트 트리거 없이 상태만 확인).
private enum CapsLockPermissions {
    static var inputMonitoring: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }
    static var accessibility: Bool { AXIsProcessTrusted() }
}

// MARK: - Input Mode IDs
private enum InputModeID {
    static let korean  = "io.github.hiking90.inputmethod.Ongeul"
    static let english = "io.github.hiking90.inputmethod.Ongeul.English"

    static func from(_ mode: InputMode) -> String {
        mode == .korean ? korean : english
    }

    static func toMode(_ id: String) -> InputMode? {
        if id == korean { return .korean }
        if id == english { return .english }
        return nil
    }
}

// MARK: - Lock Overlay (화면 중앙 잠금 표시)

private final class LockOverlay {
    static let shared = LockOverlay()

    private let panel: NSPanel
    private let imageView: NSImageView
    private var hideTimer: Timer?

    private init() {
        let size = NSSize(width: 80, height: 80)
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true
        )
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        panel.isOpaque = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false

        let bg = NSView(frame: NSRect(origin: .zero, size: size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        bg.layer?.cornerRadius = 16
        bg.layer?.masksToBounds = true

        imageView = NSImageView(frame: NSRect(x: 16, y: 16, width: 48, height: 48))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.contentTintColor = .white

        bg.addSubview(imageView)
        panel.contentView = bg
    }

    func show(locked: Bool) {
        let symbolName = locked ? "lock.fill" : "lock.open.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 40, weight: .medium)
        imageView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)

        let screen = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? .zero
        let x = screen.midX - panel.frame.width / 2
        let y = screen.midY - panel.frame.height / 2
        panel.setFrameOrigin(NSPoint(x: x, y: y))

        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideTimer?.invalidate()
        let timer = Timer(timeInterval: 0.6, repeats: false) { [weak self] _ in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                self.panel.animator().alphaValue = 0
            })
        }
        RunLoop.main.add(timer, forMode: .common)
        hideTimer = timer
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        panel.alphaValue = 0
    }
}

// MARK: - Preferences Panel (비활성화 패널 기반 설정)

private final class PreferencesPanel {
    static let shared = PreferencesPanel()

    private let panel: NSPanel
    private let togglePopup: NSPopUpButton
    private let layoutPopup: NSPopUpButton
    private let escapeCheckbox: NSButton
    private let inputSourceLockCheckbox: NSButton
    private let toggleModifierSuppressionCheckbox: NSButton
    private let toggleKeyTitles: [(ToggleKey, String)]

    private init() {
        toggleKeyTitles = [
            (.rightCommand, NSLocalizedString("prefs.toggleKey.rightCommand", comment: "")),
            (.rightOption,  NSLocalizedString("prefs.toggleKey.rightOption", comment: "")),
            (.hangulKey,    NSLocalizedString("prefs.toggleKey.hangulKey", comment: "")),
            (.leftShift,    NSLocalizedString("prefs.toggleKey.leftShift", comment: "")),
            (.rightShift,   NSLocalizedString("prefs.toggleKey.rightShift", comment: "")),
            (.shiftSpace,   NSLocalizedString("prefs.toggleKey.shiftSpace", comment: "")),
            (.capsLock,     NSLocalizedString("prefs.toggleKey.capsLock", comment: "")),
        ]

        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.title = NSLocalizedString("prefs.title", comment: "")
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        panel.hidesOnDeactivate = false

        // -- 한/영 전환 키 --
        let toggleLabel = NSTextField(labelWithString: NSLocalizedString("prefs.toggleKey.label", comment: ""))
        togglePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (_, title) in toggleKeyTitles {
            togglePopup.addItem(withTitle: title)
        }
        // CapsLock 메뉴 항목에 tooltip 설정
        if let capsLockIndex = toggleKeyTitles.firstIndex(where: { $0.0 == .capsLock }),
           let menuItem = togglePopup.item(at: capsLockIndex) {
            menuItem.toolTip = NSLocalizedString("prefs.capsLockDelay", comment: "")
        }
        // -- 한글 자판 --
        let layoutLabel = NSTextField(labelWithString: NSLocalizedString("prefs.layout.label", comment: ""))
        layoutPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        layoutPopup.addItem(withTitle: NSLocalizedString("prefs.layout.2standard", comment: ""))
        layoutPopup.addItem(withTitle: NSLocalizedString("prefs.layout.3_390", comment: ""))
        layoutPopup.addItem(withTitle: NSLocalizedString("prefs.layout.3final", comment: ""))

        // 라벨-팝업 그리드 (열 정렬)
        let settingsGrid = NSGridView(views: [
            [toggleLabel, togglePopup],
            [layoutLabel, layoutPopup],
        ])
        settingsGrid.rowSpacing = 12
        settingsGrid.columnSpacing = 8
        settingsGrid.column(at: 0).xPlacement = .trailing
        settingsGrid.column(at: 1).xPlacement = .leading
        settingsGrid.setContentHuggingPriority(.required, for: .horizontal)
        settingsGrid.setContentHuggingPriority(.required, for: .vertical)

        // -- ESC → 영문 전환 --
        escapeCheckbox = NSButton(
            checkboxWithTitle: NSLocalizedString("prefs.escapeToEnglish", comment: ""),
            target: nil, action: nil
        )

        // -- 입력기 고정 --
        inputSourceLockCheckbox = NSButton(
            checkboxWithTitle: NSLocalizedString("prefs.inputSourceLock", comment: ""),
            target: nil, action: nil
        )

        // -- 전환 키의 modifier 기능 억제 (doc 35) --
        toggleModifierSuppressionCheckbox = NSButton(
            checkboxWithTitle: NSLocalizedString("prefs.toggleModifierSuppression", comment: ""),
            target: nil, action: nil
        )
        toggleModifierSuppressionCheckbox.toolTip =
            NSLocalizedString("prefs.toggleModifierSuppression.tip", comment: "")

        // -- 버전 및 개발자 정보 --
        let separator = NSBox()
        separator.boxType = .separator

        let linkTitle = NSAttributedString(string: "github.com/hiking90/ongeul", attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ])
        let projectLink = NSButton(title: "", target: nil, action: #selector(openProjectPage(_:)))
        projectLink.attributedTitle = linkTitle
        projectLink.bezelStyle = .inline
        projectLink.isBordered = false

        // -- 버튼 --
        let cancelButton = NSButton(
            title: NSLocalizedString("prefs.cancel", comment: ""),
            target: nil, action: #selector(cancelClicked(_:))
        )
        cancelButton.keyEquivalent = "\u{1b}"  // Escape
        let okButton = NSButton(
            title: NSLocalizedString("prefs.ok", comment: ""),
            target: nil, action: #selector(okClicked(_:))
        )
        okButton.keyEquivalent = "\r"  // Enter
        let buttonRow = NSStackView(views: [cancelButton, okButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        // -- 헤더: 아이콘 + 앱 이름 --
        let headerGroup = NSStackView()
        headerGroup.orientation = .horizontal
        headerGroup.alignment = .centerY
        headerGroup.spacing = 8

        let iconView = NSImageView(frame: NSRect(x: 0, y: 0, width: 48, height: 48))
        iconView.imageScaling = .scaleProportionallyUpOrDown
        if let iconPath = Bundle.main.pathForImageResource("AppIcon"),
           let icon = NSImage(contentsOfFile: iconPath) {
            iconView.image = icon
        }
        iconView.widthAnchor.constraint(equalToConstant: 48).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 48).isActive = true

        let titleLabel = NSTextField(labelWithString: "온글(Ongeul)")
        titleLabel.font = NSFont.systemFont(ofSize: 16, weight: .semibold)

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let versionLabel = NSTextField(labelWithString: "v\(version)")
        versionLabel.font = NSFont.systemFont(ofSize: 12)
        versionLabel.textColor = .secondaryLabelColor

        let titleGroup = NSStackView(views: [titleLabel, versionLabel])
        titleGroup.orientation = .vertical
        titleGroup.alignment = .leading
        titleGroup.spacing = 2

        headerGroup.addArrangedSubview(iconView)
        headerGroup.addArrangedSubview(titleGroup)

        // -- 전체 레이아웃 --
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .centerX
        container.spacing = 12
        container.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        container.addArrangedSubview(headerGroup)

        // 그리드 + 체크박스를 하나의 설정 그룹으로 묶어 정렬
        let checkboxGroup = NSStackView(views: [
            escapeCheckbox, inputSourceLockCheckbox, toggleModifierSuppressionCheckbox,
        ])
        checkboxGroup.orientation = .vertical
        checkboxGroup.alignment = .leading
        checkboxGroup.spacing = 8

        let settingsGroup = NSStackView(views: [settingsGrid, checkboxGroup])
        settingsGroup.orientation = .vertical
        settingsGroup.alignment = .centerX
        settingsGroup.spacing = 12

        container.setCustomSpacing(20, after: headerGroup)
        container.addArrangedSubview(settingsGroup)
        container.addArrangedSubview(separator)
        container.addArrangedSubview(projectLink)
        container.addArrangedSubview(buttonRow)

        panel.contentView = container

        // 콘텐츠에 맞게 패널 크기 자동 조절
        // 세로 NSStackView: fittingSize.height에는 상하 edgeInsets 포함, 좌우는 미포함
        container.layoutSubtreeIfNeeded()
        let fitting = container.fittingSize
        let insets = container.edgeInsets
        panel.setContentSize(NSSize(
            width: fitting.width + insets.left + insets.right,
            height: fitting.height
        ))

        // target을 init 완료 후 설정 (self 참조)
        projectLink.target = self
        cancelButton.target = self
        okButton.target = self
        togglePopup.target = self
        togglePopup.action = #selector(toggleKeyChanged(_:))
    }

    /// 전환 키 선택이 바뀌면 modifier 억제 체크박스의 활성 여부를 맞춘다 (doc 35).
    /// 억제 대상이 아닌 키(Shift 계열·Shift+Space·CapsLock·한/영 키)에서는 아무 효과가
    /// 없으므로 회색으로 보여준다.
    @objc private func toggleKeyChanged(_ sender: Any?) {
        toggleModifierSuppressionCheckbox.isEnabled =
            toggleKeyTitles[togglePopup.indexOfSelectedItem].0.suppressesModifier
    }

    func show() {
        // 현재 설정값 로드
        let currentToggleIndex = toggleKeyTitles.firstIndex { $0.0 == OngeulInputController.toggleKey } ?? 0
        togglePopup.selectItem(at: currentToggleIndex)

        switch OngeulInputController.savedLayoutId {
        case "3-390": layoutPopup.selectItem(at: 1)
        case "3-final": layoutPopup.selectItem(at: 2)
        default: layoutPopup.selectItem(at: 0)
        }

        escapeCheckbox.state = OngeulInputController.escapeToEnglish ? .on : .off
        inputSourceLockCheckbox.state = OngeulInputController.inputSourceLock ? .on : .off
        toggleModifierSuppressionCheckbox.state =
            OngeulInputController.toggleModifierSuppression ? .on : .off
        // 억제 대상이 아닌 전환 키에서는 아무 효과가 없으므로 비활성화해 보여준다.
        toggleModifierSuppressionCheckbox.isEnabled =
            OngeulInputController.toggleKey.suppressesModifier

        panel.center()
        panel.orderFrontRegardless()
    }

    @objc private func okClicked(_ sender: Any?) {
        let previousToggleKey = OngeulInputController.toggleKey
        let newToggleKey = toggleKeyTitles[togglePopup.indexOfSelectedItem].0
        let transitioningToCapsLock = (previousToggleKey != .capsLock && newToggleKey == .capsLock)

        // CapsLock으로 신규 전환 시, 결손 권한이 있으면 안내 시트.
        // 둘 다 부여돼 있으면 시트 없이 즉시 commit.
        if transitioningToCapsLock {
            let missingInput  = !CapsLockPermissions.inputMonitoring
            let missingAccess = !CapsLockPermissions.accessibility
            if missingInput || missingAccess {
                presentCapsLockPermissionAlert(
                    missingInput: missingInput,
                    missingAccess: missingAccess,
                    previousToggleKey: previousToggleKey,
                    newToggleKey: newToggleKey
                )
                return
            }
        }

        commitSettings(previousToggleKey: previousToggleKey, newToggleKey: newToggleKey)
        panel.orderOut(nil)
    }

    /// 실제 설정 적용 + KeyEventTap 재설치 + HID 모니터 lifecycle.
    /// okClicked에서 직접 또는 권한 시트 confirm 후 호출.
    private func commitSettings(previousToggleKey: ToggleKey, newToggleKey: ToggleKey) {
        OngeulInputController.toggleKey = newToggleKey

        // CapsLock 전환 키 변경 시 LED OFF (잔존 상태 정리).
        // 조건 1: 실제 전이가 일어난 경우만 (toggleKey 변경 없이 OK만 누른 경우는 건드리지 않음).
        // 조건 2: 본연 CapsLock 잠금 중에는 사용자가 명시적으로 켠 LED 상태 존중 (doc 32 §10 전역 유지).
        if previousToggleKey != newToggleKey
            && (previousToggleKey == .capsLock || newToggleKey == .capsLock)
            && CapsLockHIDMonitor.shared.mode != .hidRealLockOn {
            CapsLockSync.setState(false)
        }

        let newLayout: String
        switch layoutPopup.indexOfSelectedItem {
        case 1: newLayout = "3-390"
        case 2: newLayout = "3-final"
        default: newLayout = "2-standard"
        }
        OngeulInputController.savedLayoutId = newLayout
        OngeulInputController.escapeToEnglish = escapeCheckbox.state == .on
        OngeulInputController.inputSourceLock = inputSourceLockCheckbox.state == .on
        // 억제 대상이 아닌 전환 키에서는 체크박스가 비활성이므로 그 상태를 저장하지 않고
        // 기존 설정을 유지한다 (Shift 계열을 골랐다가 되돌려도 설정이 살아남는다).
        if toggleModifierSuppressionCheckbox.isEnabled {
            OngeulInputController.toggleModifierSuppression =
                toggleModifierSuppressionCheckbox.state == .on
        }

        os_log("Settings saved: toggleKey=%{public}@ layoutId=%{public}@ escapeToEnglish=%{public}d suppressToggleModifier=%{public}d",
               log: log, type: .default,
               OngeulInputController.toggleKey.rawValue, newLayout,
               OngeulInputController.escapeToEnglish,
               OngeulInputController.toggleModifierSuppression)

        KeyEventTap.toggleKey = OngeulInputController.toggleKey
        KeyEventTap.suppressToggleModifier = OngeulInputController.toggleModifierSuppression
        KeyEventTap.shared.install()

        // HID 모니터 lifecycle (toggleKey 전이 시)
        if newToggleKey == .capsLock {
            // controller 주입을 start() 이전에 — race 방지 (activateServer 호출 전이라도
            // 사용자가 prefs 닫고 즉시 CapsLock 누르면 HID 콜백이 fire될 수 있음).
            CapsLockHIDMonitor.shared.controller = KeyEventTap.resolvedController
            do {
                try CapsLockHIDMonitor.shared.start()
            } catch {
                os_log("CapsLockHIDMonitor.start failed: %{public}@",
                       log: log, type: .error, String(describing: error))
            }
        } else if previousToggleKey == .capsLock {
            CapsLockHIDMonitor.shared.stop()
        }
    }

    /// 결손 권한 안내 시트 — 결손 종류에 따라 버튼 동적 구성.
    /// "설정 열기" 클릭 → 해당 페인 + commit. "취소" → toggleKey 원복.
    private func presentCapsLockPermissionAlert(
        missingInput: Bool,
        missingAccess: Bool,
        previousToggleKey: ToggleKey,
        newToggleKey: ToggleKey
    ) {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("prefs.capsLockSheet.title", comment: "")

        var lines = [NSLocalizedString("prefs.capsLockSheet.intro", comment: "")]
        if missingInput {
            lines.append(NSLocalizedString("prefs.capsLockSheet.needInput", comment: ""))
        }
        if missingAccess {
            lines.append(NSLocalizedString("prefs.capsLockSheet.needAccess", comment: ""))
        }
        lines.append(NSLocalizedString("prefs.capsLockSheet.restart", comment: ""))
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.alertStyle = .informational

        // 결손 종류별 동적 버튼 (가장 첫 추가가 default)
        var openActions: [(NSApplication.ModalResponse, () -> Void)] = []
        if missingInput {
            alert.addButton(withTitle: NSLocalizedString("prefs.capsLockSheet.openInput", comment: ""))
            let resp = NSApplication.ModalResponse(
                NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + openActions.count
            )
            openActions.append((resp, { PrivacyPane.inputMonitoring.open() }))
        }
        if missingAccess {
            alert.addButton(withTitle: NSLocalizedString("prefs.capsLockSheet.openAccess", comment: ""))
            let resp = NSApplication.ModalResponse(
                NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + openActions.count
            )
            openActions.append((resp, { PrivacyPane.accessibility.open() }))
        }
        alert.addButton(withTitle: NSLocalizedString("prefs.cancel", comment: ""))

        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self = self else { return }
            if let action = openActions.first(where: { $0.0 == response }) {
                action.1()  // 해당 Privacy 페인 열기
                self.commitSettings(previousToggleKey: previousToggleKey, newToggleKey: newToggleKey)
            } else {
                // 취소 — popup을 이전 값으로 되돌리고 commit 안 함
                if let idx = self.toggleKeyTitles.firstIndex(where: { $0.0 == previousToggleKey }) {
                    self.togglePopup.selectItem(at: idx)
                }
            }
            self.panel.orderOut(nil)
        }
    }

    @objc private func cancelClicked(_ sender: Any?) {
        panel.orderOut(nil)
    }

    @objc private func openProjectPage(_ sender: Any?) {
        if let url = URL(string: "https://github.com/hiking90/ongeul") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Input Controller

@objc(OngeulInputController)
class OngeulInputController: IMKInputController {
    #if DEBUG
    static var coordinator: InputStateCoordinator = .init()
    #else
    static let coordinator = InputStateCoordinator()
    #endif
    private var coordinator: InputStateCoordinator { Self.coordinator }

    private var loadedLayoutId: String?
    /// 로드/파싱에 실패한 레이아웃 id. 키 입력마다 `loadLayoutIfNeeded`가 호출되므로,
    /// 깨진 레이아웃에 대해 매 키스트로크마다 파일 IO·파싱·에러 로그가 반복되는 것을 막는다.
    /// 설정에서 다른 레이아웃으로 바꾸면 desiredLayoutId가 달라져 자연히 재시도된다.
    private var failedLayoutId: String?
    private var toggleDetector = ToggleDetector()

    /// 합성 이벤트 마커 (CGEvent userData)
    private enum SyntheticEvent: Int64 {
        case enter = 0x4F6E_0001         // 기존 syntheticEnterMarker(0x4F6E6765)에서 변경
        case autoSwitch = 0x4F6E_0002    // Phase 3에서 사용

        static func from(_ event: NSEvent) -> SyntheticEvent? {
            guard let cgEvent = event.cgEvent else { return nil }
            return SyntheticEvent(rawValue: cgEvent.getIntegerValueField(.eventSourceUserData))
        }
    }

    // 현재 조합 중인 텍스트 (composedString 콜백용)
    private var currentComposingText: String?

    // SelectMode 디바운스: 토글 직후 macOS IMK가 ~100–350ms 동안 keystroke dispatch를
    // stall하는 문제를 우회하기 위해, 마지막 keystroke로부터 selectModeIdleInterval 동안
    // 추가 입력이 없을 때 selectMode를 호출한다.
    private(set) var pendingSelectModeId: String?
    private var pendingSelectModeTask: DispatchWorkItem?
    private static let selectModeIdleInterval: TimeInterval = 0.6

    // Focus-steal correction (FocusStealCorrector로 추출).
    // 인스턴스는 lazy 초기화 — coordinator/KeyEventTap 의존성이 모두 준비된 후 사용.
    private lazy var focusSteal: FocusStealCorrector = {
        let c = FocusStealCorrector(
            evidence: CGEventTapKeyEvidence(),
            scheduler: MainQueueScheduler(),
            mode: Self.coordinator
        )
        c.delegate = self
        return c
    }()

    #if DEBUG
    /// 테스트에서 Bundle.main 대신 사용할 레이아웃 디렉토리 URL
    var testLayoutsURL: URL?
    #endif

    // Chromium-based apps auto-commit marked text on focus loss via their
    // renderer process (resignFirstResponder → Blur → ImeFinishComposingText).
    // Detected at runtime by looking for "*Helper (Renderer).app" inside the
    // app bundle — the multi-process renderer helper unique to Chromium.
    private static var chromiumAppCache: [String: Bool] = [:]

    private var clientAutoCommitsMarkedText: Bool {
        guard let bundleId = currentBundleId else { return false }
        if let cached = Self.chromiumAppCache[bundleId] {
            return cached
        }
        let result = Self.isChromiumBased(bundleId: bundleId)
        Self.chromiumAppCache[bundleId] = result
        return result
    }

    private static func isChromiumBased(bundleId: String) -> Bool {
        guard let app = NSWorkspace.shared.runningApplications.first(
                where: { $0.bundleIdentifier == bundleId }),
              let bundleURL = app.bundleURL else {
            return false
        }
        let frameworksPath = bundleURL.appendingPathComponent("Contents/Frameworks").path
        guard let contents = try? FileManager.default.contentsOfDirectory(atPath: frameworksPath) else {
            return false
        }
        // Chromium apps place renderer helpers directly in Contents/Frameworks/
        // (Electron) or inside *.framework/Helpers/ (Chrome, Edge, Brave, etc.)
        if contents.contains(where: { $0.hasSuffix("Helper (Renderer).app") }) {
            return true
        }
        for name in contents where name.hasSuffix(".framework") {
            let helpersPath = (frameworksPath as NSString).appendingPathComponent(name)
            // Check versioned and unversioned Helpers paths
            for sub in ["Helpers", "Versions/Current/Helpers"] {
                let dir = (helpersPath as NSString).appendingPathComponent(sub)
                if let helpers = try? FileManager.default.contentsOfDirectory(atPath: dir),
                   helpers.contains(where: { $0.hasSuffix("Helper (Renderer).app") }) {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Settings (UserDefaults)

    private static let toggleKeyKey = "toggleKey"
    private static let layoutIdKey = "layoutId"
    private static let escapeToEnglishKey = "escapeToEnglish"
    private static let inputSourceLockKey = "inputSourceLock"
    private static let toggleModifierSuppressionKey = "toggleModifierSuppression"

    fileprivate static var toggleKey: ToggleKey {
        get {
            let raw = UserDefaults.standard.string(forKey: toggleKeyKey) ?? "rightCommand"
            return ToggleKey(rawValue: raw) ?? .rightCommand
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: toggleKeyKey)
        }
    }

    fileprivate static var savedLayoutId: String {
        get {
            UserDefaults.standard.string(forKey: layoutIdKey) ?? "2-standard"
        }
        set {
            UserDefaults.standard.set(newValue, forKey: layoutIdKey)
        }
    }

    fileprivate static var escapeToEnglish: Bool {
        get {
            if UserDefaults.standard.object(forKey: escapeToEnglishKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: escapeToEnglishKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: escapeToEnglishKey) }
    }

    fileprivate static var inputSourceLock: Bool {
        get {
            if UserDefaults.standard.object(forKey: inputSourceLockKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: inputSourceLockKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: inputSourceLockKey)
            if newValue {
                InputSourceLock.shared.start()
            } else {
                InputSourceLock.shared.stop()
            }
        }
    }

    /// 전환 키(오른쪽 ⌘/⌥)를 순수 한/영 키로 쓸지 (doc 35, issue #22).
    /// 기본값 켬 — 오른쪽 ⌘를 한/영 키로 고른 사용자는 그 키의 단축키 역할을 포기한
    /// 것이고, 켜두지 않으면 전환 직후 롤오버가 ⌘A 같은 파괴적 단축키로 발화한다.
    /// 왼쪽 ⌘/⌥는 그대로 동작하므로 잃는 것이 없다.
    fileprivate static var toggleModifierSuppression: Bool {
        get {
            if UserDefaults.standard.object(forKey: toggleModifierSuppressionKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: toggleModifierSuppressionKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: toggleModifierSuppressionKey) }
    }

    private static var hasPromptedAccessibility = false
    private static var hasStartedInputSourceLock = false

    /// 현재 macOS TIS가 가리키는 Ongeul 모드를 반환. TIS가 Ongeul이 아니거나 조회 실패 시 nil.
    /// activateApp이 "사용자가 메뉴바에서 직접 전환"을 감지하는 힌트로 사용한다.
    private static func currentSystemInputMode() -> InputMode? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        let id = unsafeBitCast(
            TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
            to: CFString.self
        ) as String
        return InputModeID.toMode(id)
    }

    /// 현재 macOS 키보드 입력 소스가 Ongeul(한/영 중 하나)인지.
    /// KeyEventTap이 activeController 폴백을 "Ongeul이 실제 활성일 때만" 적용하기 위해 사용 (doc 33 #1).
    static func isOngeulActiveInputSource() -> Bool { currentSystemInputMode() != nil }

    /// 진단 로그용. nil은 TIS가 Ongeul이 아님(ABC 등)을 뜻한다.
    private static func modeName(_ mode: InputMode?) -> String {
        switch mode {
        case .korean: return "korean"
        case .english: return "english"
        case nil: return "other"
        }
    }

    /// activateServer가 아이콘 동기화를 위해 selectMode를 호출할지 판단한다.
    ///
    /// TIS가 Ongeul의 다른 모드를 가리킬 때만 true다. TIS가 Ongeul이 아니면(systemMode == nil)
    /// 호출하지 않는다. 앱이 secure input 진입 등으로 ABC를 고른 직후 activateServer가 오면,
    /// 여기서 selectMode로 Ongeul을 다시 고르는 순간 앱의 ABC 처리와 겹쳐 IMK 세션이
    /// deactivate된 채 다시 activate되지 않는다 (issue #28). Ongeul이 아닌 소스에서 되돌리는
    /// 일은 사용자가 켠 InputSourceLock만 맡는다. InputSourceLock은 TIS 변경 알림 경로에서
    /// deactivateServer를 기다린 뒤 복귀한다.
    static func needsSelectModeOnActivate(systemMode: InputMode?, mode: InputMode) -> Bool {
        guard let systemMode else { return false }
        return systemMode != mode
    }

    /// 테스트가 activateServer 없이 세션의 앱을 지정할 수 있도록 internal로 둔다.
    var currentBundleId: String?

    /// currentBundleId의 English Lock 상태 캐시.
    /// KeyEventTap 콜백에서 매 키 이벤트마다 isCurrentAppLocked()가 호출되어
    /// UserDefaults dictionary lookup이 누적되는 것을 방지한다.
    /// activateApp 결과 적용 후, 그리고 toggleLock 후 갱신한다.
    private var cachedLockedForCurrentApp: Bool = false

    private func refreshLockCache() {
        cachedLockedForCurrentApp = currentBundleId.map { coordinator.isLocked($0) } ?? false
    }

    // MARK: - Lifecycle

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        KeyEventTap.activeController = self
        KeyEventTap.lastController = self

        // 이전 focus-steal 세션 초기화 (deactivateServer 없이 재호출되는 경우 대비)
        focusSteal.cancel()

        if !AXIsProcessTrusted() {
            if !Self.hasPromptedAccessibility {
                Self.hasPromptedAccessibility = true
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
                AXIsProcessTrustedWithOptions(options)
            }
        } else {
            KeyEventTap.toggleKey = Self.toggleKey
            KeyEventTap.suppressToggleModifier = Self.toggleModifierSuppression
            KeyEventTap.shared.install()
        }

        if !Self.hasStartedInputSourceLock {
            Self.hasStartedInputSourceLock = true
            if Self.inputSourceLock {
                InputSourceLock.shared.start()
            }
        }

        // 놓친 notification 보조 확인 — Ongeul이 아닌 keyboard layout이면 복귀
        if Self.inputSourceLock {
            InputSourceLock.shared.verifyAndRecover(source: "activateServer")
        }

        loadLayoutIfNeeded()

        // 업데이트 확인 (guard 앞에 배치하여 early return에 영향받지 않도록)
        Task { @MainActor in
            UpdateChecker.shared.checkIfNeeded()
        }

        guard let bundleId = (sender as? (any IMKTextInput))?.bundleIdentifier() else { return }
        currentBundleId = bundleId

        // Pre-cache Chromium detection so deactivateServer always hits the cache.
        if Self.chromiumAppCache[bundleId] == nil {
            Self.chromiumAppCache[bundleId] = Self.isChromiumBased(bundleId: bundleId)
        }

        let systemMode = Self.currentSystemInputMode()
        let effect = coordinator.activateApp(
            bundleId: bundleId,
            systemMode: systemMode,
            session: self
        )
        refreshLockCache()
        if let client = sender as? (any IMKTextInput) {
            applyEffect(effect, to: client)
        }

        // 아이콘 동기화 — 단, 시스템 입력 소스가 이미 현재 모드와 일치하면 selectMode를
        // 호출하지 않는다. Chromium 계열 앱(Chrome, Claude 데스크톱)은 selectMode로 입력
        // 소스를 (재)assert하면 IMK 세션을 deactivate→activate로 재생성하는데, 그 재활성화가
        // 다시 이 selectMode를 호출해 ~10Hz 피드백 루프(menu() 폭주)를 만들고 그 사이 키
        // 입력이 deactivate 틈으로 유실된다. 모드가 실제로 어긋났을 때만 1회 갱신하면,
        // 갱신 직후 systemMode가 일치하게 되어 다음 activate에서 루프가 끊긴다.
        cancelSelectMode()
        let needsSelectMode = Self.needsSelectModeOnActivate(
            systemMode: systemMode, mode: coordinator.mode)
        os_log("activateServer: %{public}@ tis=%{public}@ → mode=%{public}@ tisDirty=%d selectMode=%d unsynced=%d",
               log: log, type: .default, bundleId, Self.modeName(systemMode),
               Self.modeName(coordinator.mode), coordinator.tisDirty ? 1 : 0, needsSelectMode ? 1 : 0,
               effect.appliedUnsyncedMode ? 1 : 0)
        if needsSelectMode, effect.appliedUnsyncedMode {
            // 미반영 모드를 적용한 복귀다 (doc 36). 여기서 selectMode를 호출하면 10ms 안에 문서의
            // 입력 소스 복원이 덮어쓰고, 복귀 직후의 키 전달이 약 0.5초 멈출 수 있다(측정).
            // debounce 경로로 넘겨 입력이 idle일 때 한 번만 호출한다.
            scheduleSelectMode(InputModeID.from(coordinator.mode))
        } else if needsSelectMode, let client = sender as? (any IMKTextInput) {
            let modeId = InputModeID.from(coordinator.mode)
            client.selectMode(modeId)
        }

        // CapsLock이 toggle key일 때 방어적 LED OFF
        // (다른 앱에서 CapsLock이 켜진 상태로 전환된 경우 대비).
        // 단 본연 CapsLock 잠금 중에는 사용자가 명시적으로 켠 LED 유지 (doc 32 §10 전역).
        if Self.toggleKey == .capsLock
            && KeyEventTap.shared.isInstalled
            && CapsLockHIDMonitor.shared.mode != .hidRealLockOn {
            CapsLockSync.setState(false)
        }

        // HID 모니터 lifecycle — toggleKey == .capsLock일 때만 start.
        // 멱등 (이미 시작돼 있으면 즉시 return). 권한 미부여 등으로 실패하면 로깅만,
        // CGEventTap 폴백이 자동으로 동작. 메뉴바 헬스 항목이 사용자에게 안내.
        if Self.toggleKey == .capsLock {
            CapsLockHIDMonitor.shared.controller = self
            do {
                try CapsLockHIDMonitor.shared.start()
            } catch {
                os_log("CapsLockHIDMonitor.start failed: %{public}@",
                       log: log, type: .info, String(describing: error))
            }
        }

        // Focus-steal correction: 키 입력 시점에 한글 모드였고, English Lock이 아닌 경우만
        // handleKeyDown/deactivateServer에서 keyBuffer를 지우지 않으므로,
        // 정상 타이핑 중 누적된 오래된 키를 제거하여 false positive를 방지한다.
        let now = CFAbsoluteTimeGetCurrent()
        KeyEventTap.keyBuffer.removeAll { now - $0.timestamp > 0.2 }

        if KeyEventTap.keyBufferWasKoreanMode, !KeyEventTap.keyBuffer.isEmpty,
           !coordinator.isLocked(bundleId) {
            focusSteal.startCorrection()
        } else {
            KeyEventTap.keyBuffer = []
        }
    }

    override func composedString(_ sender: Any!) -> Any! {
        return (currentComposingText ?? "") as NSString
    }

    override func commitComposition(_ sender: Any!) {
        guard let client = sender as? (any IMKTextInput) else { return }
        let result = coordinator.flush()
        applyResult(result, to: client)
    }

    override func deactivateServer(_ sender: Any!) {
        // 본연 CapsLock(realLockOn) 활성 중 세션 종료(앱 전환/포커스 상실) → 강제 해제.
        // realLockOn은 영문에 커플링돼 있어 다른 앱으로 끌고 가면 엔진 모드 drift가 생기므로,
        // 세션 한정으로 종료하고 진입 직전 모드로 엔진을 복원한다 (doc 32 §10).
        // 복원을 coordinator.deactivate(per-app 저장)보다 *먼저* 수행 → 영문이 저장되는 것 방지.
        if let restore = CapsLockHIDMonitor.shared.exitRealLockForSessionEnd() {
            coordinator.restoreModeAfterRealLock(restore)
        }

        focusSteal.cancel()
        os_log("deactivateServer: %{public}@ tis=%{public}@ mode=%{public}@",
               log: log, type: .default, currentBundleId ?? "nil",
               Self.modeName(Self.currentSystemInputMode()), Self.modeName(coordinator.mode))
        keepPendingSelectModeAsUnsynced()

        // keyBuffer는 activateServer에서만 정리 (focus-steal 증거 보존)

        if KeyEventTap.activeController === self {
            KeyEventTap.activeController = nil
        }
        let flushResult = coordinator.deactivate(for: currentBundleId)
        if let client = sender as? (any IMKTextInput) {
            if flushResult.committed != nil && !clientAutoCommitsMarkedText {
                applyResult(flushResult, to: client)
            }
        }
        super.deactivateServer(sender)
        // ABC 전환 알림을 받고 이 deactivate를 기다리던 복귀가 있으면 진행시킨다.
        InputSourceLock.shared.sessionDidDeactivate()
    }

    // MARK: - Menu

    override func menu() -> NSMenu! {
        os_log("menu() called", log: log, type: .default)
        let menu = NSMenu()

        // CapsLock 모드 + HID 모니터 미활성(권한 미부여 등) → 헬스 안내 항목.
        if Self.toggleKey == .capsLock && !CapsLockHIDMonitor.shared.isStarted {
            let warningItem = NSMenuItem(
                title: NSLocalizedString("menu.capsLockNeedsPermission", comment: ""),
                action: #selector(openCapsLockPermission(_:)),
                keyEquivalent: "")
            warningItem.target = self
            menu.addItem(warningItem)
            menu.addItem(NSMenuItem.separator())
        }

        let prefsItem = NSMenuItem(
            title: NSLocalizedString("menu.preferences", comment: ""),
            action: #selector(openPreferences(_:)),
            keyEquivalent: "")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let updateItem = NSMenuItem(
            title: NSLocalizedString("menu.checkForUpdate", comment: ""),
            action: #selector(checkForUpdate(_:)),
            keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())

        let helpItem = NSMenuItem(
            title: NSLocalizedString("menu.help", comment: ""),
            action: #selector(openHelp(_:)),
            keyEquivalent: "")
        helpItem.target = self
        menu.addItem(helpItem)

        return menu
    }

    @objc private func checkForUpdate(_ sender: Any?) {
        Task { @MainActor in
            UpdateChecker.shared.checkForUpdate(silent: false)
        }
    }

    @objc private func openHelp(_ sender: Any?) {
        if let url = URL(string: "https://hiking90.github.io/ongeul/") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 메뉴바 헬스 항목 클릭 — 결손 권한 페인 열기 + HID 재시작 시도.
    @objc private func openCapsLockPermission(_ sender: Any?) {
        if !CapsLockPermissions.inputMonitoring {
            PrivacyPane.inputMonitoring.open()
        } else if !CapsLockPermissions.accessibility {
            PrivacyPane.accessibility.open()
        }
        // 즉시 재시도 — 권한이 이미 부여된 상태일 수도 있고, 부여 직후 사용자가 다시 호출할 수도 있음.
        do {
            try CapsLockHIDMonitor.shared.start()
        } catch {
            os_log("CapsLockHIDMonitor.start retry failed: %{public}@",
                   log: log, type: .info, String(describing: error))
        }
    }

    @objc private func openPreferences(_ sender: Any?) {
        os_log("openPreferences called", log: log, type: .default)
        DispatchQueue.main.async {
            PreferencesPanel.shared.show()
        }
    }

    // MARK: - Key Event Handling

    override func recognizedEvents(_ sender: Any!) -> Int {
        let events: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]
        return Int(events.rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event = event,
              let client = sender as? (any IMKTextInput) else {
            return false
        }

        if event.type == .keyDown {
            bumpSelectModeIdle()
        }

        loadLayoutIfNeeded()

        if event.type == .flagsChanged {
            return handleFlagsChanged(event, client: client)
        }

        if event.type == .keyDown {
            return handleKeyDown(event, client: client)
        }

        return false
    }

    // MARK: - Private: Modifier Key Handling (ToggleDetector에 위임)

    private func handleFlagsChanged(_ event: NSEvent, client: any IMKTextInput) -> Bool {
        // CGEventTap이 설치되어 있으면 tap에서 이미 처리했으므로 스킵
        // (접근성 미허용 시에만 이 경로로 폴백)
        if KeyEventTap.shared.isInstalled { return false }

        // CapsLock 전환 (CGEventTap 미설치 폴백, doc 30 SET 의미론)
        if Self.toggleKey == .capsLock && event.keyCode == KeyCode.capsLock {
            let capsLockOn = event.modifierFlags.contains(.capsLock)
            // CapsLockSync.setState() echo 필터링
            guard CapsLockSync.shouldHandle(capsLockOn: capsLockOn) else { return false }
            guard !isCurrentAppLocked() else { return false }
            guard let effect = coordinator.setModeFromCapsLockPress(
                korean: capsLockOn, for: currentBundleId
            ) else { return false }
            applyEffect(effect, to: client)
            return false  // flagsChanged는 소비하지 않음
        }

        let action = toggleDetector.handleFlagsChanged(
            keyCode: event.keyCode,
            flags: event.modifierFlags,
            toggleKey: Self.toggleKey
        )
        switch action {
        case .none:
            return false
        case .toggle:
            guard let effect = coordinator.toggleMode(for: currentBundleId)
            else { return false }
            applyEffect(effect, to: client)
            return true
        case .englishLockToggle:
            guard let bundleId = currentBundleId else { return false }
            let effect = coordinator.toggleLock(for: bundleId)
            refreshLockCache()
            applyEffect(effect, to: client)
            return true
        }
    }

    // MARK: - Private: Toggle / Lock / Vim Escape (KeyEventTap entry points)

    /// doc 34: flip은 client와 무관하게 수행한다 (엔진은 전역 싱글턴). client는 부수 효과
    /// (조합 flush 삽입, selectMode)에만 필요하며, 없으면 applyEffect가 폐기/이연 처리한다.
    /// 예전처럼 client() guard로 flip 자체를 막으면 IMK 세션 공백(앱 자가업데이트 후 재실행
    /// 등)에서 토글이 로그 없이 죽는다.
    func performToggleFromTap() {
        guard let effect = coordinator.toggleMode(for: currentBundleId) else { return }
        applyEffect(effect, to: self.client())
    }

    /// KeyEventTap의 CapsLock flagsChanged 분기에서 호출 (doc 30 SET 의미론).
    /// `korean: true` ⇒ 한글 모드 SET, `false` ⇒ 영문 모드 SET.
    /// 사용자가 CapsLock을 누른 결과 LED 상태를 입력 모드에 반영하는 단방향 SET.
    /// client 없이도 SET은 수행한다 (doc 34).
    func performCapsLockModeSet(korean: Bool) {
        guard let effect = coordinator.setModeFromCapsLockPress(
            korean: korean, for: currentBundleId
        ) else { return }
        applyEffect(effect, to: self.client())
    }

    /// CapsLockHIDMonitor의 길게-누름 임계 발화에서 호출 (doc 32).
    /// 본연 CapsLock 활성화 = 영문 모드 SET + alpha-lock ON.
    /// macOS native parity: 길게 누르면 항상 *uppercase English* 환경 (현재 모드 무관).
    /// client 없이도 SET+LED는 수행한다 (doc 34) — 호출자인 HID 모니터는 이미 자기 상태
    /// 머신을 realLockOn으로 전이시킨 뒤라, 여기서 중단하면 모니터/엔진/LED가 drift한다.
    func performEnterRealCapsLock() {
        // 영문 모드로 SET (현재 모드 무관). setMode가 syncCapsLock=false라 LED 안 건드림.
        if let effect = coordinator.setModeFromCapsLockPress(
            korean: false, for: currentBundleId
        ) {
            applyEffect(effect, to: self.client())
        }
        // .hidRealLockOn 게이트가 active이므로 doc 30 mode-sync는 LED를 안 건드림 →
        // 본연 CapsLock LED를 직접 ON으로 set.
        CapsLockSync.setState(true)
    }

    /// CapsLockHIDMonitor의 본연 CapsLock exit에서 호출 (doc 32, macOS native parity).
    /// 진입 직전 모드로 복원 + LED OFF.
    /// 예: "한글 → 길게 → 영문+caps → 짧은 탭"이 한국어 + LED OFF로 환원되어 단일 동작 시퀀스 완결.
    /// LED는 HID 모드에서 *본연 CapsLock 활성 여부* 만을 표현하므로, 복원된 모드와 무관하게 항상 OFF.
    /// client 없이도 복원+LED는 수행한다 (doc 34) — enter와 동일한 drift 방지.
    func performExitRealCapsLock(restoreMode: InputMode) {
        let korean = (restoreMode == .korean)
        // 모드 복원 (setMode가 syncCapsLock=false + HID 모드라 LED는 안 만짐).
        if let effect = coordinator.setModeFromCapsLockPress(
            korean: korean, for: currentBundleId
        ) {
            applyEffect(effect, to: self.client())
        }
        // LED는 항상 OFF — HID 모드에서 LED = realLockOn 표시 전용.
        CapsLockSync.setState(false)
    }

    /// 탭 콜백에서 resolvedController가 전혀 없을 때의 정적 flip 경로 (doc 34).
    /// 엔진은 전역 싱글턴이므로 flip에 컨트롤러/client가 불필요하다. English Lock은
    /// coordinator.isLocked가 판정하고(`isLocked(nil) == false`), 조합 flush 결과는 죽은
    /// 세션의 것이므로 폐기해도 안전하다(doc 34 안전성 증명). TIS/아이콘 동기화는 tisDirty
    /// 플래그를 통해 다음 activateServer가 청산한다.
    static func performStaticToggleFromTap() {
        guard let effect = coordinator.toggleMode(for: coordinator.activeAppBundleId)
        else { return }
        os_log("static flip (no controller): mode → %{public}@ (dropped commit=%d)",
               log: log, type: .default,
               coordinator.mode == .korean ? "korean" : "english",
               effect.processResult?.committed != nil ? 1 : 0)
    }

    /// CapsLock flagsChanged의 정적 SET 경로 (doc 34). performStaticToggleFromTap과 동일 근거.
    static func performStaticCapsLockModeSet(korean: Bool) {
        guard let effect = coordinator.setModeFromCapsLockPress(
            korean: korean, for: coordinator.activeAppBundleId
        ) else { return }
        os_log("static capsLock SET (no controller): mode → %{public}@ (dropped commit=%d)",
               log: log, type: .default,
               coordinator.mode == .korean ? "korean" : "english",
               effect.processResult?.committed != nil ? 1 : 0)
    }

    func performVimEscapeFromTap() {
        guard let client: any IMKTextInput = self.client() else { return }
        applyResult(coordinator.flush(), to: client)
        if let effect = coordinator.escapeToEnglish(
            for: currentBundleId, enabled: Self.escapeToEnglish
        ) {
            applyEffect(effect, to: client)
        }
    }

    func performEnglishLockToggleFromTap() {
        guard let client: any IMKTextInput = self.client(),
              let bundleId = currentBundleId
        else { return }
        let effect = coordinator.toggleLock(for: bundleId)
        refreshLockCache()
        applyEffect(effect, to: client)

        // Lock 토글은 modeChanged=false이므로 아이콘 별도 동기화 (디바운스)
        let modeId = InputModeID.from(coordinator.mode)
        scheduleSelectMode(modeId)
    }

    /// KeyEventTap에서 호출: 현재 앱이 English Lock 상태인지 반환.
    /// 매 키 이벤트마다 호출되므로 캐시된 값을 반환한다.
    /// 캐시 갱신: activateServer/toggleLock 직후.
    func isCurrentAppLocked() -> Bool {
        cachedLockedForCurrentApp
    }

    /// 탭 콜백이 "이 컨트롤러로 토글을 적용할 수 있는가"를 동기 판정한다.
    /// 탭 콜백은 메인 런루프에서 실행되므로 client() 동기 호출이 안전하다.
    var hasLiveClient: Bool { self.client() != nil }

    // MARK: - Input Mode Management

    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        // kTSMDocumentInputModePropertyTag = 'imim' = 0x696D696D
        guard tag == 0x696D696D,
              let modeId = value as? String
        else {
            super.setValue(value, forTag: tag, client: sender)
            return
        }

        // 외부에서 모드를 강제했으므로 보류된 selectMode는 stale.
        cancelSelectMode()

        let targetMode: InputMode = (modeId == InputModeID.english) ? .english : .korean
        os_log("setValue(imim): %{public}@ %{public}@ → %{public}@",
               log: log, type: .default, currentBundleId ?? "nil",
               Self.modeName(coordinator.mode), Self.modeName(targetMode))

        // 미반영 모드를 적용한 직후의 setValue는 문서의 입력 소스 복원이 지정한 전환 전 모드다
        // (doc 36). 따르지 않고 엔진 모드를 유지한다. TIS 반영은 debounce 경로에 맡긴다.
        if case .keepEngine(let kept) = coordinator.decideExternalMode(targetMode, session: self) {
            os_log("setValue(imim): unsynced kept engine (%{public}@ %{public}@)",
                   log: log, type: .default, currentBundleId ?? "nil", Self.modeName(kept))
            scheduleSelectMode(InputModeID.from(kept))
            return
        }

        // re-entrancy 방지: 이미 동일 모드면 무시.
        // 단 시스템이 엔진과 같은 모드를 알려 왔으므로 TIS 동기 관측이다 → dirty 청산 (doc 34).
        guard coordinator.mode != targetMode else {
            coordinator.markTisSynced()
            return
        }

        // English Lock 상태면 외부 변경 거부 → 강제로 English 아이콘 복원
        // 사용자에게 잠금 상태임을 시각적으로 알림 (왜 안 바뀌는지 명확히)
        if let bundleId = currentBundleId, coordinator.isLocked(bundleId) {
            (sender as? (any IMKTextInput))?.selectMode(InputModeID.english)
            LockOverlay.shared.show(locked: true)
            return
        }

        // 내부 상태 동기화 + 조합 중 문자 flush
        if let result = coordinator.setModeFromExternal(targetMode, for: currentBundleId),
           let client = sender as? (any IMKTextInput) {
            applyResult(result, to: client)
        }
    }

    // MARK: - Private: Key Processing

    private func handleKeyDown(_ event: NSEvent, client: any IMKTextInput) -> Bool {
        // Focus-steal corrector에 먼저 위임. 가드 순서 보존:
        //   1. synthetic backspace 카운트다운 → return false (시스템 통과)
        //   2. buffering/expectingBackspace/replayPending 가드 → return true (소비)
        //   3. corrector 무관 → 정상 처리 진행
        switch focusSteal.handle(keyCode: event.keyCode, keyLabel: keyLabelFromEvent(event)) {
        case .syntheticBackspaceConsumed: return false
        case .consumed: return true
        case .passThrough: break
        }

        // keyBuffer는 activateServer에서만 정리한다.
        // handleKeyDown/deactivateServer가 activateServer보다 먼저 실행되어
        // focus-steal 증거를 파괴하는 것을 방지.

        // 합성 이벤트 → 시스템에 통과 (routeKeyDown 진입 전, cancelOnKeyDown 전에 가드)
        if let synthetic = SyntheticEvent.from(event) {
            switch synthetic {
            case .enter, .autoSwitch: return false
            }
        }

        toggleDetector.cancelOnKeyDown()

        let action = routeKeyDown(
            keyCode: event.keyCode,
            characters: event.characters,
            modifiers: event.modifierFlags,
            engineMode: coordinator.mode,
            toggleKey: Self.toggleKey
        )
        return executeAction(action, event: event, client: client)
    }

    private func executeAction(
        _ action: KeyDownAction,
        event: NSEvent,
        client: any IMKTextInput
    ) -> Bool {
        switch action {
        case .shiftSpaceToggle, .hangulKeyToggle:
            guard let effect = coordinator.toggleMode(for: currentBundleId)
            else { return false }
            applyEffect(effect, to: client)
            return true

        case .passToSystem:
            return false

        case .flushAndPassToSystem:
            applyResult(coordinator.flush(), to: client)
            return false

        case .backspace:
            let result = coordinator.backspace()
            applyResult(result, to: client)
            return result.handled

        case .enter:
            let hadComposing = currentComposingText != nil
            let result = coordinator.flush()
            applyResult(result, to: client)
            if hadComposing, AXIsProcessTrusted() {
                postSyntheticKey(event: event, marker: .enter)
                return true
            }
            return false

        case .space:
            applyResult(coordinator.flush(), to: client)
            return false

        case .escape:
            applyResult(coordinator.flush(), to: client)
            if let effect = coordinator.escapeToEnglish(
                for: currentBundleId, enabled: Self.escapeToEnglish
            ) {
                applyEffect(effect, to: client)
            }
            return false

        case .processKey(let label):
            let result = coordinator.processKey(key: label)
            applyResult(result, to: client)
            return result.handled

        case .flushUnknownKey:
            applyResult(coordinator.flush(), to: client)
            return false
        }
    }

    /// 키를 합성하여 재전송 (Enter 합성 및 자동전환 후 boundary key 재전송 공용)
    private func postSyntheticKey(event: NSEvent, marker: SyntheticEvent) {
        let keyCode = event.keyCode
        let originalFlags = event.cgEvent?.flags ?? []
        DispatchQueue.main.async {
            let src = CGEventSource(stateID: .hidSystemState)
            for keyDown in [true, false] {
                if let ev = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: keyDown) {
                    ev.flags = originalFlags
                    ev.setIntegerValueField(.eventSourceUserData, value: marker.rawValue)
                    ev.post(tap: .cghidEventTap)
                }
            }
        }
    }

    // MARK: - Private: Key Label Conversion

    private func keyLabelFromEvent(_ event: NSEvent) -> String? {
        guard let chars = event.characters else { return nil }
        return keyLabel(
            characters: chars,
            capsLock: event.modifierFlags.contains(.capsLock),
            shift: event.modifierFlags.contains(.shift)
        )
    }

    // MARK: - Private: Result Application

    private func applyResult(_ result: ProcessResult, to client: any IMKTextInput) {
        if let committed = result.committed {
            client.insertText(
                committed as NSString,
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )
        }

        if let composing = result.composing {
            currentComposingText = composing
            let styled = NSAttributedString(string: composing, attributes: [
                .underlineStyle: 0,
                .backgroundColor: NSColor.clear,
            ])
            client.setMarkedText(
                styled,
                selectionRange: NSRange(location: composing.count, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )
        } else {
            currentComposingText = nil
            client.setMarkedText(
                "" as NSString,
                selectionRange: NSRange(location: 0, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: NSNotFound)
            )
        }
    }

    /// client가 nil이어도 호출 가능 (doc 34): flip/전역 상태는 이미 coordinator에서 완료된
    /// 뒤이므로, client가 필요한 부수 효과만 폐기(조합 flush)하거나 이연(selectMode —
    /// fireSelectMode가 발화 시점에 client를 재확인)한다.
    private func applyEffect(_ effect: StateEffect, to client: (any IMKTextInput)?) {
        if let result = effect.processResult {
            if let client {
                applyResult(result, to: client)
            } else {
                // client 없음 = 그 조합이 속한 세션이 죽음 (doc 34 안전성 증명) → 폐기 안전.
                os_log("applyEffect without client: flush dropped (committed=%d)",
                       log: log, type: .error, result.committed != nil ? 1 : 0)
            }
        }
        if effect.modeChanged {
            os_log("mode → %{public}@", log: log, type: .default,
                   coordinator.mode == .korean ? "korean" : "english")

            // 메뉴바 아이콘 동기화 — 디바운스: 사용자 입력이 idle 상태가 될 때 호출.
            // 즉시 호출하면 macOS IMK가 ~100–350ms keystroke dispatch를 stall한다.
            let modeId = InputModeID.from(coordinator.mode)
            scheduleSelectMode(modeId)
        }
        switch effect.lockOverlay {
        case .show(let locked):
            os_log("lock overlay: %{public}@", log: log, type: .default,
                   locked ? "locked" : "unlocked")
            LockOverlay.shared.show(locked: locked)
        case .hide:
            LockOverlay.shared.hide()
        case nil:
            break
        }
    }

    // MARK: - Private: SelectMode Debounce

    /// 모드 변경 시 호출. 사용자 입력이 idle 상태가 될 때까지 selectMode를 지연한다.
    /// 같은 modeId로 연속 호출되면 타이머만 재시작; 다른 modeId면 보류 대상이 갱신된다.
    func scheduleSelectMode(_ modeId: String) {
        pendingSelectModeId = modeId
        pendingSelectModeTask?.cancel()
        let task = DispatchWorkItem { [weak self] in
            self?.fireSelectMode()
        }
        pendingSelectModeTask = task
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.selectModeIdleInterval, execute: task)
    }

    /// deactivateServer에서 호출. 보류된 selectMode를 호출하지 않고 그 모드를 보관한다 (doc 36).
    ///
    /// 세션이 끝난 이유가 입력 소스 변경이면, 여기서 selectMode를 호출하는 순간 사용자가 방금
    /// 고른 소스를 덮어쓴다(#39). 이 시점에는 앱 전환과 구분할 수 없다: TIS는 아직 Ongeul로
    /// 읽히고 변경 알림은 1~55ms 뒤에 온다. 보관한 모드는 같은 앱의 activateServer가 다시
    /// 오면 coordinator가 엔진에 적용한다.
    ///
    /// 모드는 coordinator.mode가 아니라 보류된 modeId에서 얻는다. 다음 앱의 activateServer가
    /// 먼저 도착했으면 coordinator.mode는 이미 그 앱의 모드다.
    ///
    /// 테스트 호스트에서는 super.deactivateServer를 호출할 수 없어 이 부분만 분리했다.
    func keepPendingSelectModeAsUnsynced() {
        guard let modeId = pendingSelectModeId else { return }
        cancelSelectMode()
        guard let bundleId = currentBundleId, let mode = InputModeID.toMode(modeId) else { return }
        coordinator.keepUnsyncedMode(mode, for: bundleId, session: self)
        os_log("deactivateServer: unsynced kept (%{public}@ %{public}@)",
               log: log, type: .default, bundleId, Self.modeName(mode))
    }

    /// keyDown 진입 시 호출. 보류 중일 때만 타이머 재시작 (idle 카운트 리셋).
    private func bumpSelectModeIdle() {
        guard let modeId = pendingSelectModeId else { return }
        scheduleSelectMode(modeId)
    }

    /// 보류된 selectMode를 폐기 (외부 모드 변경, 새 client attach 등 stale 상황).
    private func cancelSelectMode() {
        pendingSelectModeTask?.cancel()
        pendingSelectModeTask = nil
        pendingSelectModeId = nil
    }

    /// 타이머 만료 또는 flush 시 호출. client가 없으면 조용히 폐기.
    ///
    /// TIS가 Ongeul이 아니면 호출하지 않는다 (issue #28). 한/영 전환 후 0.6초 안에 앱이 ABC를
    /// 고르고 deactivateServer를 보내면, flush된 selectMode가 앱의 ABC 처리와 겹친다.
    /// 폐기해도 tisDirty가 남아 있으므로 다음 activateServer가 모드 불일치를 보고 동기화한다.
    private func fireSelectMode() {
        let modeId = pendingSelectModeId
        pendingSelectModeTask = nil
        pendingSelectModeId = nil
        guard let modeId, let client: any IMKTextInput = self.client() else { return }
        guard Self.isOngeulActiveInputSource() else {
            os_log("fireSelectMode: dropped — tis=other (%{public}@)", log: log, type: .default, modeId)
            return
        }
        os_log("fireSelectMode: %{public}@", log: log, type: .default, modeId)
        // TIS 반영이 끝나므로 이 앱의 미반영 모드는 더 필요 없다 (doc 36).
        coordinator.unsyncedModeDidSync(session: self)
        client.selectMode(modeId)
    }

    // MARK: - Private: Layout Loading

    private func loadLayoutIfNeeded() {
        let desiredLayoutId = Self.savedLayoutId
        guard loadedLayoutId != desiredLayoutId else { return }
        // 이미 실패한 레이아웃이면 키스트로크마다 재시도하지 않는다 (N2).
        guard failedLayoutId != desiredLayoutId else { return }

        let isInitialLoad = (loadedLayoutId == nil)

        let url: URL?
        #if DEBUG
        if let testURL = testLayoutsURL {
            url = testURL.appendingPathComponent("\(desiredLayoutId).json5")
        } else {
            url = Bundle.main.url(forResource: desiredLayoutId, withExtension: "json5")
        }
        #else
        url = Bundle.main.url(forResource: desiredLayoutId, withExtension: "json5")
        #endif

        guard let url, let json = try? String(contentsOf: url, encoding: .utf8) else {
            os_log("Failed to load layout: %{public}@.json5", log: log, type: .error, desiredLayoutId)
            failedLayoutId = desiredLayoutId
            return
        }

        do {
            if let flushResult = try coordinator.loadLayout(json: json, isInitialLoad: isInitialLoad),
               let client = self.client() {
                applyResult(flushResult, to: client)
            }
            loadedLayoutId = desiredLayoutId
            failedLayoutId = nil
        } catch {
            os_log("Failed to parse layout: %{public}@", log: log, type: .error, String(describing: error))
            failedLayoutId = desiredLayoutId
        }
    }
}

// MARK: - FocusStealDelegate

extension OngeulInputController: FocusStealDelegate {
    func focusStealApplyResult(_ result: ProcessResult) {
        guard let client: any IMKTextInput = self.client() else { return }
        applyResult(result, to: client)
    }

    func focusStealPostSyntheticBackspaces(count: Int) {
        let src = CGEventSource(stateID: .hidSystemState)
        for _ in 0..<count {
            if let down = CGEvent(keyboardEventSource: src, virtualKey: KeyCode.backspace, keyDown: true) {
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: src, virtualKey: KeyCode.backspace, keyDown: false) {
                up.post(tap: .cghidEventTap)
            }
        }
    }

    func focusStealSyncIconKorean() {
        // focus-steal은 한글 모드를 강제하므로 보류된 selectMode는 stale.
        cancelSelectMode()
        self.client()?.selectMode(InputModeID.korean)
    }

    var focusStealCurrentBundleId: String? { currentBundleId }

    var focusStealHasAttachedClient: Bool { self.client() != nil }
}
