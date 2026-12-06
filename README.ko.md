# Little Chrome

[English](README.md) | **한국어**

macOS에서 Arc의 **Little Arc** 경험을 **Google Chrome (멀티 프로필)** 기반으로 재현하는 개인용 도구입니다.

## 주요 기능

- **실시간 OAuth/쿠키 양방향 공유**: 실제 Chrome 프로세스의 지정 프로필(`--profile-directory` + `--app=<URL>`)로 미니멀 팝업 창을 열어 Chrome 메인 창과 로그인 세션이 100% 공유됩니다.
- **프로필별 직접 실행 앱 + 단일 프로필 피커 앱 공존**:
  - `Little Chrome (<Profile>).app`: 지정된 Chrome 프로필의 팝업을 선택 단계 없이 즉시 실행
  - `Little Chrome.app`: 클릭 시 마우스 근처에 프로필 선택 피커를 표시 (`1`~`9`·`↑↓`·`Enter`/클릭으로 팝업 열기, `⌘+클릭`/`⌘+Enter`로 메인 창 열기, `Esc` 취소)
- **미니멀 플로팅 바 & 단축키**:
  - 플로팅 바에는 **Chrome에서 열기(`↗`)**와 **팝업 닫기(`✕`)** 아이콘 2개만 표시됩니다.
  - **Chrome에서 열기 (`⇧⌘O`)**: 같은 프로필의 Chrome 메인 창 새 탭으로 이동 (가능한 경우 리로드 없이 탭 승격)
  - **팝업 닫기 (`✕` 또는 지정 단축키)**: 깜빡임 없이 원래 작업하던 앱(Slack 등)으로 즉시 복귀
  - **주소 보기 / 이동 (`⌘L`)**: 평소엔 주소를 숨기고 `⌘L`을 누르면 Arc Command Bar 스타일의 URL 편집창 표시 (`Enter`: 팝업 이동, `⌘+Enter`: Chrome 메인 창에서 열기)
- **팝업 위치·크기 자동 기억**: 팝업 창을 원하는 위치/크기로 옮겨 두면 다음 팝업도 같은 위치·크기로 열립니다.

---

## 설치 방법

### 1. macOS `.app` 번들 생성 및 Native Host 등록

터미널에서 스크립트를 실행하면 로컬 Google Chrome 프로필 목록이 표시되며, **원하는 프로필만 번호로 선택**해 `/Applications`에 설치할 수 있습니다.

```bash
./macos/sync-profiles.sh
```

주요 옵션:
```bash
# 현재 Chrome 프로필 및 설치 상태만 확인
./macos/sync-profiles.sh --list

# 비인터랙티브로 특정 프로필만 지정해 설치
./macos/sync-profiles.sh --profiles "Work,Personal" --picker

# 설치된 Little Chrome 앱 선택 삭제
./macos/sync-profiles.sh --remove
```

### 2. Chrome 확장 프로그램 로드 (프로필별 1회)

Little Chrome을 사용할 각 Chrome 프로필에서:

1. 주소창에 `chrome://extensions` 입력
2. 우상단 **개발자 모드** 활성화
3. **압축해제된 확장 프로그램을 로드합니다** 클릭 → 이 저장소의 `extension/` 폴더 선택
4. (선택) `chrome://extensions/shortcuts`에서 **Chrome에서 열기**(기본 `⇧⌘O`) 및 **깜빡임 없이 팝업 닫기** 단축키를 원하는 키로 변경할 수 있습니다.

### 3. macOS 브라우저 연결

설치된 `Little Chrome.app` 및 `Little Chrome (<Profile>).app`은 표준 macOS 웹 브라우저(`http`/`https`, `public.html`)로 등록됩니다.
- macOS **시스템 설정 → 데스크탑 및 Dock → 기본 웹 브라우저**에서 직접 선택하거나,
- 원하는 URL 라우터 앱/런처의 대상 브라우저로 연결해 사용할 수 있습니다.

---

## 팁 & 트러블슈팅

- **Space 전환 없이 현재 화면 위에 띄우기**: macOS Dock의 Google Chrome 아이콘 우클릭 → `옵션` → `할당 대상`이 `없음`인지 확인하세요.
- **프로필이 추가/이름 변경된 경우**: `./macos/sync-profiles.sh`를 다시 실행하면 최신 Chrome 프로필 목록에 맞춰 `.app`과 `profiles.json`이 갱신됩니다.
