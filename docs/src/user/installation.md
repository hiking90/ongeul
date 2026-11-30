# 설치

## .pkg 설치 (권장)

1. [GitHub Releases](https://github.com/hiking90/ongeul/releases) 페이지에서 최신 `.pkg` 파일을 다운로드합니다.
2. 다운로드한 `.pkg` 파일을 더블클릭합니다.
3. Installer의 안내에 따라 설치합니다. `/Library/Input Methods`에 설치되며 관리자 권한이 필요합니다.
4. 설치가 끝나면 Installer가 로그아웃을 요구합니다. 로그아웃한 뒤 다시 로그인합니다.

> **업데이트할 때도 로그아웃이 필요합니다.** 기존 Ongeul 위에 설치하면 다시 로그인할 때까지 입력 소스 목록에서 Ongeul이 사라집니다. 이전에 추가한 입력 소스는 다시 로그인하면 그대로 복원됩니다.

> **0.4.1 이하에서 "현재 사용자만"으로 설치한 경우**: 업데이트하면 `~/Library/Input Methods`의 설치본이 삭제되고 `/Library/Input Methods`로 옮겨집니다.

### 서명과 공증

0.4.0부터 Ongeul은 Apple Developer ID 인증서로 서명되고 Apple의 공증(notarization)을
받습니다. Gatekeeper 경고 없이 바로 설치할 수 있으며, 별도의 우회 절차가 필요 없습니다.

> **0.3.x 이하에서 업데이트하는 경우**: 서명 방식이 바뀌었기 때문에 이전에 부여한
> **손쉬운 사용**·**입력 모니터링** 권한이 한 번 초기화됩니다. 업데이트 후 아래 절차대로
> 권한을 다시 부여해 주세요.

### 입력기 등록

`.pkg` 설치가 완료되면, macOS에 Ongeul을 입력 소스로 등록해야 합니다. 등록하지 않으면 Ongeul이 설치되어 있어도 입력기로 사용할 수 없습니다.

> 입력 소스 목록에 Ongeul이 보이지 않는다면 로그아웃 후 다시 로그인한 뒤 시도하세요.

1. 메뉴 막대 우측의 **입력기 아이콘** 을 클릭합니다.
2. 드롭다운 메뉴 하단의 **"Open Keyboard Settings..."** 를 선택합니다.

<p align="center">
<img src="images/menubar-keyboard-settings.png" alt="메뉴 막대에서 Open Keyboard Settings 선택" width="229">
</p>

3. 현재 설정된 입력 소스 목록이 표시됩니다. 좌측 하단의 **+** 버튼을 클릭합니다.

<p align="center">
<img src="images/input-source-list.png" alt="입력 소스 목록에서 + 버튼 클릭" width="500">
</p>

4. 왼쪽 언어 목록에서 **한국어** 를 선택합니다.
5. 오른쪽에 나타나는 입력기 목록에서 **Ongeul** 을 선택하고 **추가** 를 클릭합니다.

<p align="center">
<img src="images/add-input-source.png" alt="입력 소스 추가에서 Korean > Ongeul 선택" width="450">
</p>

6. 다시 **+** 버튼을 클릭하고, 왼쪽 언어 목록의 **영어**에서 **온글 (영어)**를 선택해 추가합니다. 시스템 언어가 영어이면 **Ongeul (English)**로 표시됩니다.

> **온글 (영어)**가 없으면 한/영 전환 시 커서 옆에 한/A가 표시되지 않고, [입력기 고정](features/input-source-lock.md)이 영문 모드 대신 한글 모드로 복원합니다.

#### 기존 입력 소스 정리

Ongeul은 한글과 영문을 모두 하나의 입력기에서 처리하므로, 기존 한글 입력기(예: 2-Set Korean)는 제거하는 것을 권장합니다.

1. 입력 소스 목록에서 기존 **한글 입력기**를 선택하고 **−** 버튼으로 제거합니다.

> **ABC** 입력 소스는 macOS 기본 입력기로 삭제할 수 없습니다. Ongeul이 영문 입력도 처리하므로 ABC가 남아 있어도 무방합니다.

> 기존 한글 입력기를 제거하고 Ongeul만 사용하면 입력 소스 전환으로 인한 지연이 크게 줄어듭니다. 자세한 설정은 [시작하기](getting-started.md) 페이지를 참고하세요.

### 손쉬운 사용(Accessibility) 권한

Ongeul은 **손쉬운 사용(Accessibility)** 권한이 필요합니다. 이 권한이 부여되면 Ongeul이 시스템 레벨에서 키 이벤트를 가로채어(CGEventTap) 모든 앱에서 안정적으로 동작합니다.

#### 왜 필요한가요?

macOS의 입력기 프레임워크(InputMethodKit)만으로는 해결할 수 없는 앱별 호환성 문제들이 있습니다. Accessibility 권한이 부여되면 Ongeul이 시스템 레벨(CGEventTap)에서 키 이벤트를 직접 처리하여 이러한 문제를 해결합니다.

- **토큰 필드 조합 글자 중복**: 메시지 앱의 "받는 사람" 입력창 등 토큰 필드(NSTokenField)에서 한글 조합 중 Enter를 누르면 마지막 조합 글자가 중복 입력되는 macOS 버그가 있습니다. 예를 들어 "홍길동"을 입력하고 Enter를 누르면 토큰 `[홍길동]` 옆에 "동"이 추가로 나타납니다. Accessibility 권한이 있으면 텍스트 확정과 Enter 키 전달을 별도 이벤트 사이클로 분리하여 이 문제를 방지합니다.
- **Shift+Space 한/영 전환 시 공백 삽입**: JetBrains IDE(RustRover, IntelliJ, WebStorm 등), iTerm2 등 일부 앱은 자체적인 키 입력 처리를 구현하여 입력기의 키 처리 결과를 무시합니다. 이로 인해 Shift+Space로 한/영 전환 시 공백 문자가 함께 삽입됩니다. Accessibility 권한이 있으면 키 이벤트가 앱에 도달하기 전에 시스템 레벨에서 가로채므로 이 문제가 발생하지 않습니다.

> 권한이 없어도 기본적인 한글 입력과 오른쪽 Command 전환은 정상 동작합니다. 위 문제들이 발생하는 특정 앱에서만 차이가 있으며, 해당 상황에서는 기존 방식으로 폴백하여 동작합니다.

#### 권한 설정 방법

Ongeul을 입력 소스로 등록하고 처음 활성화하면, 다음과 같은 Accessibility 권한 요청 다이얼로그가 자동으로 표시됩니다.

<p align="center">
<img src="images/accessibility-dialog.png" alt="Accessibility 권한 요청 다이얼로그" width="400">
</p>

1. 다이얼로그에서 **"Open System Settings"** 를 클릭합니다.
2. **손쉬운 사용** 설정 화면이 열리면 목록에서 **Ongeul** 을 찾아 토글을 켭니다.

<p align="center">
<img src="images/accessibility-settings.png" alt="손쉬운 사용 설정에서 Ongeul 토글" width="500">
</p>

**다이얼로그가 표시되지 않는 경우:**

1. **시스템 설정** 을 엽니다.
2. **개인 정보 보호 및 보안** → **손쉬운 사용** 을 선택합니다.
3. 목록에서 **Ongeul** 을 찾아 토글을 켭니다.
4. 목록에 Ongeul이 보이지 않는 경우, 하단의 **+** 버튼을 클릭하고 `/Library/Input Methods/Ongeul.app`을 선택합니다.

> **업데이트 시 참고**: 0.4.2 설치 패키지부터는 같은 Developer ID로 서명된 버전에서 업데이트하면 Accessibility 권한이 유지됩니다. 0.4.1 이하의 설치 패키지는 업데이트할 때마다 권한을 초기화하므로, 그 버전으로 올라온 뒤 권한이 풀렸다면 위 절차에 따라 다시 부여해 주세요. **0.3.x 이하에서 올라올 때도** 서명이 바뀌므로 한 번 초기화됩니다.

## 소스에서 빌드

개발 환경에서 직접 빌드하려면 [빌드](../dev/building.md) 페이지를 참고하세요.

```bash
# 빌드 + 설치
./scripts/install.sh
```

## 요구사항

- macOS 14.0 (Sonoma) 이상
- Apple Silicon (aarch64) 또는 Intel (x86_64)
