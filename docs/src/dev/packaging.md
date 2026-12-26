# 패키징

`scripts/package.sh`로 universal `.pkg` 설치 파일을 생성합니다.

## 사전 준비

Intel(x86_64) 타겟이 설치되어 있어야 합니다:

```bash
rustup target add x86_64-apple-darwin
```

## 패키지 생성

```bash
./scripts/package.sh
```

결과물: `build/Ongeul-<version>.pkg`

## 빌드 과정

`package.sh`는 다음 단계를 수행합니다:

1. **사전 검증**: x86_64 타겟 설치 확인
2. **aarch64 빌드**: `build.sh aarch64-apple-darwin`
3. **x86_64 빌드**: `build.sh x86_64-apple-darwin`
4. **Universal 바이너리**: `lipo`로 양쪽 아키텍처 바이너리를 합침
5. **코드 서명**: `ONGEUL_SIGN_ID`가 있으면 Developer ID + hardened runtime, 없으면 ad-hoc
6. **패키지 생성**: `pkgbuild` → `productbuild` (`ONGEUL_INSTALLER_ID`가 있으면 서명)
7. **공증**: 자격 증명이 있으면 `notarytool submit --wait` → `stapler staple`

## 패키지 구조

```
scripts/pkg/
  distribution.xml     # Installer 설정 (제목, 요구사항, 설치 옵션)
  resources/
    welcome.html       # 설치 시작 화면
    conclusion.html    # 설치 완료 화면
  preinstall           # 설치 전 스크립트 (프로세스 종료, 설치 전 상태 기록, ~/Library 설치본 정리)
  postinstall          # 설치 후 스크립트 (TCC 리셋, 입력 소스 등록)
```

### distribution.xml

- 설치 대상: macOS 14.0 이상
- 아키텍처: x86_64, arm64
- 설치 위치: 부팅 볼륨의 `/Library/Input Methods` (`rootVolumeOnly="true"`)

사용자 도메인은 0.4.2에서 제거했습니다. 사용자 도메인의 스크립트는 사용자 권한으로 실행되어
`/Library`의 기존 앱을 지우지 못하므로, 앱이 두 곳에 남아 TIS 항목이 중복됩니다.

설치 프로그램의 대상 선택 화면은 `<domains>` 대신 `rootVolumeOnly="true"`를 써서 없앴습니다.
설치 프로그램에서 확인한 동작은 다음과 같습니다.

| `distribution.xml` | 소개 화면에서 "계속"을 누른 뒤 | 확인한 macOS |
|---|---|---|
| `<domains enable_localSystem="true">`만 (0.4.2) | 대상 선택 화면. 고를 수 있는 항목은 "모든 사용자를 위해 설치" 하나 | 26.6.2 |
| 둘 다 없음 | 설치 유형 화면. "설치 위치 변경" 버튼이 있고, 누르면 디스크 선택 화면이 열림 | 26.6.2 |
| `rootVolumeOnly="true"`만 | 설치 유형 화면. "설치 위치 변경" 버튼 없음 | 15.7.7, 26.6.2 |

왼쪽 단계 목록의 "대상 디스크 선택" 항목은 세 경우 모두 남습니다. `rootVolumeOnly`는 Apple 문서에
deprecated로 적혀 있으므로, 새 macOS에서 화면이 다시 나오면 이 표부터 다시 측정합니다.

`<domains>`에서 `enable_currentUserHome="false"`를 설정했을 때 `installer -dominfo`의 출력만
`LocalSystem`으로 바뀌고, `installer -target CurrentUserHomeDirectory`는 그대로 `~/Library`에 설치했습니다.
`rootVolumeOnly`가 이 명령을 막는지는 측정하지 않았습니다. 어느 경우든 `preinstall`이 root가 아니면
`exit 1`로 설치를 중단합니다.

### 설치 스크립트

`tccutil reset Accessibility`는 기존 앱과 새 앱의 Team ID가 다르거나, 새 앱이 ad-hoc 서명이거나,
기존 앱이 없을 때만 실행합니다. 기존 앱의 Team ID는 `preinstall`이 스크립트 디렉터리에 파일로 남기고
`postinstall`이 읽습니다. 판단 결과는 `/var/log/install.log`에 `Ongeul:`로 시작하는 줄로 남습니다.

`--register-input-sources`(`TISRegisterInputSource`)는 기존 앱이 `/Library`와 `~/Library` 어디에도
없는 최초 설치에서만 실행합니다. 설치 직후 TIS 목록에 Ongeul 항목이 없었던 횟수는 다음과 같습니다.

| 설치 경로 | 호출함 | 호출하지 않음 |
|---|---|---|
| 최초 설치 (macOS 26.6.2) | 6회 중 0회 | 1회 중 1회 |
| 최초 설치 (macOS 15.7.7) | 3회 중 0회 | 1회 중 1회 |

기존 앱 위에 설치하면 설치 후 약 5초 안에 TIS 목록에서 Ongeul 항목이 모두 사라지고, 조회하는 동안
(최대 120초) 돌아오지 않는 경우가 있습니다. 설치 후 TIS 목록을 1초 간격으로 조회해 항목이 사라진 횟수는
다음과 같습니다(VM에서 측정, 업데이트와 이동은 0.4.1에서 0.4.2 빌드로 설치).

| 설치 경로 | macOS 26.6.2 | macOS 15.7.7 |
|---|---|---|
| 최초 설치 | 4회 중 0회 | 2회 중 0회 |
| 같은 위치 업데이트 | 4회 중 4회 | 5회 중 3회 |
| `~/Library` 설치본에서 이동 | 2회 중 2회 | 측정 안 함 |

macOS 15.7.7의 같은 위치 업데이트에서 항목이 유지된 2회는 120초 동안 3개가 그대로 남았습니다. 같은
스크립트를 동시에 실행한 VM 두 대에서도 결과가 갈렸고, 차이를 만드는 조건은 찾지 못했습니다.

0.4.0에서 0.4.1로 업데이트해도 4회 중 4회 사라졌으므로, 0.4.2에서 생긴 문제가 아닙니다. 업데이트에서
`--register-input-sources`를 호출해도 소실을 막지 못해서 호출하지 않습니다. 설치 직후 한 번만 조회하면
소실 전에 조회되는 경우가 많으므로, 측정할 때는 30초 이상 반복해서 조회합니다.

활성 상태는 `AppleEnabledInputSources`에 남아 있어서, 재부팅하거나 `killall loginwindow`로 세션을 다시
시작하면 항목이 활성 상태 그대로 복원됩니다(세션 재시작 9회 중 9회). 그래서 `distribution.xml`은
`onConclusion="RequireLogout"`으로 설치 후 로그아웃을 요구합니다. 이 값은 패키지에 고정되므로 최초
설치에서도 로그아웃을 요구합니다.

- GUI Installer: 완료 화면에서 로그아웃하면 Installer가 loginwindow에 `kAEReallyLogOut`을 보내 실제로
  로그아웃합니다. 실제 Mac에서 `~/Library`의 0.4.1을 0.4.2로 업데이트한 뒤 다시 로그인했을 때 항목 3개가
  활성 상태로 남아 있었고, 손쉬운 사용 권한도 유지됐습니다(1회). 로그아웃 전에 항목이 사라졌는지는
  조회하지 않았습니다.
- `installer` CLI: `The install requires logging out now.`를 출력하고 종료 코드 0으로 끝납니다.
  로그아웃은 하지 않으므로, CLI로 업데이트한 경우에는 직접 로그아웃해야 합니다.

설치 스크립트는 입력 소스를 활성화하지 않습니다. `tsInputModeDefaultStateKey=false`인 입력 모드에는
`TISEnableInputSource`가 `err=0`만 반환하고 상태를 바꾸지 않습니다(macOS 15.7.7, 26.6.2에서 측정).
이 값을 `true`로 바꾸면 활성화되지만 `TISDisableInputSource`도 효과가 없어져, 재부팅 후에도 켜진 상태로
남습니다.

## 코드 서명 및 공증

`package.sh`가 서명·공증·stapling까지 수행합니다. 환경 변수로 자격 증명을 넘기며,
설정하지 않으면 ad-hoc 서명으로 떨어져 로컬 테스트에는 그대로 쓸 수 있습니다
(단, 그 산출물은 다른 Mac에서 Gatekeeper에 막힙니다).

| 변수 | 용도 |
|------|------|
| `ONGEUL_SIGN_ID` | Developer ID **Application** identity (이름 또는 SHA-1 해시) |
| `ONGEUL_INSTALLER_ID` | Developer ID **Installer** identity — `.pkg` 서명용 |
| `ONGEUL_NOTARY_PROFILE` | `notarytool store-credentials`로 만든 키체인 프로필 이름 |
| `ONGEUL_SKIP_NOTARIZE` | `1`이면 공증 생략 |

인증서는 두 종류가 모두 필요합니다. 앱만 서명하고 `.pkg`를 빼면 설치 시점에 다시 막힙니다.

```bash
# 최초 1회: 공증 자격 증명을 키체인에 저장
xcrun notarytool store-credentials ongeul-notary \
    --apple-id <Apple ID> --team-id <Team ID> --password <앱 전용 비밀번호>

# identity 이름 확인
security find-identity -v | grep "Developer ID"

# 서명 + 공증까지 한 번에
export ONGEUL_SIGN_ID="Developer ID Application: <이름> (<Team ID>)"
export ONGEUL_INSTALLER_ID="Developer ID Installer: <이름> (<Team ID>)"
export ONGEUL_NOTARY_PROFILE="ongeul-notary"
./scripts/package.sh 0.4.0
```

hardened runtime(`--options runtime`)은 공증의 전제 조건이라 Developer ID 서명 시 항상
함께 켭니다.

> **서명 identity를 바꾸면 TCC 권한이 초기화됩니다.** macOS는 손쉬운 사용·입력 모니터링
> 부여를 코드 서명에 묶어 관리하므로, ad-hoc ↔ Developer ID를 오가면 그때마다 권한을
> 다시 줘야 합니다. 로컬 개발에서는 `ONGEUL_SIGN_ID`를 켜고 끄지 말고 하나로 고정하는
> 편이 편합니다.

### 릴리스

**서명·공증은 로컬에서만 합니다.** Developer ID 개인 키를 GitHub에 두지 않기 위해서입니다.
Actions 시크릿은 영지식이 아니고(복호화 키를 GitHub이 가집니다), 애초에 GitHub 호스티드
러너에서 서명하면 키가 그 VM에 평문으로 존재하게 됩니다. 키가 유출돼 Apple이 인증서를
폐기하면 이미 설치된 사용자들의 Ongeul까지 Gatekeeper가 막습니다.

`release.yml`은 태그에 맞춰 **문서만** 배포하며 시크릿을 쓰지 않습니다.

```bash
git tag v0.4.0-rc1 && git push origin v0.4.0-rc1   # 문서 배포 트리거
./scripts/release.sh v0.4.0-rc1                    # 빌드 → 서명 → 공증 → 발행
```

`release.sh`가 수행하는 일:

1. **사전 검증** — 도구(`gh`, `git-cliff`), 서명 환경 변수, 깨끗한 작업 트리,
   빌드 입력에 추적되지 않은 파일이 없는지, 태그가 origin에 있고 HEAD와 같은
   커밋인지, 같은 이름의 릴리스가 이미 없는지.
   서명·공증에 수 분이 걸리므로 실패 조건은 전부 여기서 걸러냅니다.

   빌드는 **태그의 트리가 아니라 작업 트리에서** 일어납니다. 별도 폴더로 export하지
   않습니다. "깨끗한 트리 + HEAD == 태그 + 빌드 입력에 untracked 없음" 세 조건이
   함께 그 둘의 동등성을 보장합니다. `build.sh`가 소스를 glob으로 훑기 때문에
   마지막 조건이 필요합니다 — 추적되지 않은 `.swift` 하나가 태그에 없는 코드를
   서명·공증된 릴리스에 실어 보낼 수 있습니다.
2. **빌드·서명·공증** — `package.sh` 호출
3. **Gatekeeper 검증** — `spctl -a -t install`이 통과해야 진행합니다.
   공증이나 stapling이 빠지면 여기서 멈춥니다.
4. **릴리스 노트** — `git-cliff --latest` + 설치 가이드 링크 + SHA-256
5. **발행** — `gh release create`. 태그에 `-`가 있으면 pre-release로 올려
   rc가 "Latest"를 차지하지 않게 합니다.

> **태그 push 후 문서 URL을 직접 확인하세요.** `docs/**`를 변경한 merge commit에 그대로
> 태그를 찍으면 `docs.yml`과 `release.yml`이 같은 SHA로 Pages를 배포합니다. `v0.4.1`과
> `v0.4.2`에서 두 번째 배포가 성공으로 끝났는데도 사이트 내용이 바뀌지 않아 버전 경로
> (`/0.4.1/`, `/0.4.2/`)가 404를 반환했습니다. `gh-pages` 브랜치에는 파일이 정상적으로
> 들어가므로 workflow 결과만으로는 알 수 없습니다. 사이트 응답의 `last-modified`가
> `gh-pages`의 마지막 커밋보다 이르면 이 경우입니다.
>
> 이때는 `docs.yml`을 새로 실행합니다. `docs.yml`이 배포하면서 `gh-pages`에 있는 버전별 문서를
> 함께 복원합니다. `v0.4.1`과 `v0.4.2`에서는 `docs/**`를 변경하는 새 커밋을 `main`에 넣어 새 SHA로
> 배포했습니다. `workflow_dispatch`로 실행하는 방법도 있지만, `main`의 SHA가 이미 배포된 SHA와 같을 때도
> 효과가 있는지는 확인하지 않았습니다.
>
> ```bash
> gh workflow run docs.yml --ref main
> ```
>
> 배포 단계가 실패한 run을 `gh run rerun`으로 다시 실행하면 안 됩니다. 빌드와 배포가 한 job이라 artifact
> 업로드까지 다시 실행되므로 같은 run에 `github-pages` artifact가 두 개가 되고, `deploy-pages`가 "Multiple artifacts named
> github-pages"로 실패합니다(`v0.4.2`에서 확인).
