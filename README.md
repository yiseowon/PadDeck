# PadDeck

PadDeck은 책상에 고정한 iPad를 Mac용 대시보드와 리모컨으로 활용하는 개인 프로젝트입니다. iPad 앱이 로컬 네트워크에서 Mac 에이전트를 찾고, 앱 실행·미디어 제어·캘린더·시계·사진 배경 기능을 한 화면에 제공합니다.

> 현재 버전은 개인용 프로토타입입니다. Mac 에이전트에 요청 인증이 없으므로 신뢰할 수 있는 개인 네트워크에서만 사용하세요.

## 주요 기능

- Bonjour(`_paddeck._tcp`)를 이용한 Mac 자동 검색
- 최대 18개의 앱/명령 바로가기와 iPad에서의 슬롯 편집
- Safari의 YouTube·YouTube Music 및 macOS Music 재생 상태 표시와 제어
- 재생/일시 정지, 이전/다음 곡, 탐색, 음량, 좋아요, 현재 미디어 열기
- iPad 캘린더 일정, 시계, 날짜, D-Day 표시
- 사진 보관함에서 시계 패널 배경 선택 및 위치·크기 조절
- Mac 연결 상태에 따른 iPad 화면 밝기 제어
- Mac 에이전트의 로그인 시 자동 실행을 위한 LaunchAgent 예시

## 프로젝트 구조

```text
PadDeck/
├── App/                         # SwiftUI 기반 iPad 앱
│   ├── Sources/PadDeckApp/      # 화면, 모델, Bonjour/HTTP 연결 코드
│   ├── Resources/               # Info.plist와 앱 아이콘
│   ├── project.yml              # XcodeGen 프로젝트 정의
│   └── PadDeck.xcodeproj/        # 생성된 Xcode 프로젝트
├── MacAgent/                    # macOS에서 실행되는 Swift Package
│   ├── Sources/PadDeckAgent/     # HTTP 서버와 macOS 제어 코드
│   └── LaunchAgents/             # 자동 실행용 plist 예시
├── tools/                       # 재빌드·서버 제어·Safari 실행 도구
└── simulator-*.png              # 개발 과정의 화면 예시
```

작동 흐름은 다음과 같습니다.

1. Mac 에이전트가 TCP `17321` 포트에서 HTTP 요청을 받고 Bonjour 서비스를 게시합니다.
2. iPad 앱이 Bonjour 또는 직접 연결 후보를 통해 Mac을 찾습니다.
3. iPad가 `/actions`, `/apps`, `/media/*`, `/health` 엔드포인트를 호출합니다.
4. Mac 에이전트가 AppKit, AppleScript, JXA와 macOS 명령으로 요청을 수행합니다.

## 요구 사항

- Mac: macOS 15 이상
- iPad 앱: iOS/iPadOS 18 이상
- Swift 6, 전체 Xcode와 iOS 18 SDK
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- 같은 로컬 네트워크에 연결된 Mac과 iPad
- 기능에 따른 macOS 자동화 권한 및 iPad 로컬 네트워크·캘린더·사진 권한

## 빠른 시작

### 1. Mac 에이전트 실행

```sh
cd MacAgent
swift build
.build/debug/PadDeckAgent
```

다른 터미널에서 상태를 확인합니다.

```sh
curl http://127.0.0.1:17321/health
```

정상이면 `{"ok":true}`가 반환됩니다.

### 2. iPad 프로젝트 생성

```sh
cd App
xcodegen generate
open PadDeck.xcodeproj
```

Xcode에서 다음 항목을 설정한 뒤 iPad 또는 시뮬레이터로 실행합니다.

1. PadDeck 타깃의 Signing & Capabilities에서 본인의 개발 팀 선택
2. 필요하면 번들 식별자 변경
3. 대상 iPad 선택 후 빌드·실행
4. 첫 실행 시 로컬 네트워크, 캘린더, 사진 권한 허용

`xcodebuild`가 Command Line Tools만 가리킨다면 Xcode 설정의 Locations에서 Command Line Tools를 전체 Xcode로 선택하거나 다음 명령으로 경로를 지정해야 합니다.

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

## 환경에 맞게 수정할 항목

이 백업은 제작자의 개발 환경을 기준으로 되어 있어 아래 값은 다른 Mac에서 수정해야 합니다.

- `App/Sources/PadDeckApp/MacConnection.swift`의 `directEndpoints`: 고정 IP와 호스트 이름
- `tools/rebuild-ipad.sh`의 `PROJECT`, `DERIVED`: 로컬 프로젝트와 DerivedData 경로
- `MacAgent/LaunchAgents/dev.codex.PadDeckAgent.plist`의 실행 파일 절대 경로
- `App/project.yml`의 번들 식별자와 Xcode 개발 팀

Bonjour 검색만 사용할 경우 `directEndpoints`의 고정 주소는 제거할 수 있습니다.

## 로그인 시 자동 실행

먼저 릴리스 빌드를 만듭니다.

```sh
cd MacAgent
swift build -c release
```

LaunchAgent plist 안의 실행 파일 경로를 실제 `.build/release/PadDeckAgent` 절대 경로로 바꾼 뒤 설치합니다.

```sh
cp LaunchAgents/dev.codex.PadDeckAgent.plist ~/Library/LaunchAgents/
launchctl bootstrap "gui/$(id -u)" ~/Library/LaunchAgents/dev.codex.PadDeckAgent.plist
launchctl kickstart -k "gui/$(id -u)/dev.codex.PadDeckAgent"
```

중지하고 제거하려면 다음을 실행합니다.

```sh
launchctl bootout "gui/$(id -u)" ~/Library/LaunchAgents/dev.codex.PadDeckAgent.plist
```

## 주요 HTTP 엔드포인트

| 메서드 | 경로 | 설명 |
|---|---|---|
| GET | `/health` | 에이전트 상태 확인 |
| GET | `/actions` | 기본 액션 목록 조회 |
| GET | `/apps` | Mac에 설치된 앱 목록과 아이콘 조회 |
| GET | `/media/nowplaying` | 현재 재생 정보 조회 |
| GET | `/calendar/upcoming` | Mac 캘린더 일정 조회 |
| POST | `/actions/{id}` | 앱 실행 또는 시스템 액션 수행 |
| POST | `/media/playpause` | 재생/일시 정지 |
| POST | `/media/previous`, `/media/next` | 이전/다음 항목 |
| POST | `/media/seek?progress=0...1` | 재생 위치 변경 |
| POST | `/media/volume?level=0...1` | 시스템/미디어 음량 변경 |

현재 서버는 HTTP 메서드를 엄격히 구분하지 않고 첫 요청 줄의 경로를 기준으로 처리합니다.

## 권한과 Safari 설정

- iPad 앱은 로컬 네트워크, 캘린더 전체 접근, 사진 보관함 권한을 요청합니다.
- Mac 에이전트의 미디어·캘린더 제어에는 macOS 자동화 권한 승인이 필요할 수 있습니다.
- Safari의 YouTube 탭에서 JavaScript를 실행하는 기능은 Safari 개발자 설정과 자동화 권한의 영향을 받습니다.
- `open-bundle:` 액션은 Mac에 설치된 앱의 번들 식별자를 받아 해당 앱을 실행합니다.

## 보안 주의 사항

현재 Mac 에이전트는 모든 인터페이스의 `17321` 포트에서 평문 HTTP를 수신하며 인증·암호화·요청 출처 검증을 하지 않습니다. 같은 네트워크의 다른 장치가 앱 실행, 화면 잠금, 미디어 제어 요청을 보낼 수 있습니다.

- 공용 Wi-Fi나 게스트 네트워크에서 에이전트를 실행하지 마세요.
- 외부 인터넷으로 `17321` 포트를 포워딩하지 마세요.
- Mac 방화벽에서 불필요한 인바운드 접근을 허용하지 마세요.
- 여러 사람이 쓰는 네트워크에 배포하기 전에 공유 비밀 또는 상호 인증을 추가하세요.
- 인증을 추가하기 전에는 저장소를 비공개로 유지하는 편이 안전합니다.

## 확인된 상태와 제한

- `MacAgent`는 Swift 6 환경에서 `swift build`가 성공합니다.
- 현재 검토 환경에는 전체 Xcode와 XcodeGen이 없어 iPad 타깃의 실제 빌드는 검증하지 못했습니다.
- 자동화 테스트 타깃은 아직 없습니다.
- Mac 에이전트의 단일 `main.swift`와 iPad의 큰 `DashboardView.swift`에 기능이 집중돼 있습니다.
- 네트워크 요청 크기가 8KB로 제한되고 요청 본문을 처리하지 않아 현재의 단순 경로 기반 API에만 적합합니다.
- 라이선스 파일이 없으므로 별도 허가가 없는 한 저작권자가 모든 권리를 보유합니다.

## 문제 해결

### iPad에서 Mac을 찾지 못함

- 두 기기가 같은 Wi-Fi/LAN인지 확인합니다.
- iPad 설정에서 PadDeck의 로컬 네트워크 권한을 켭니다.
- Mac에서 `curl http://127.0.0.1:17321/health`가 성공하는지 확인합니다.
- 방화벽과 VPN이 Bonjour 또는 TCP `17321`을 차단하는지 확인합니다.
- `directEndpoints`의 IP가 현재 Mac과 다르면 수정하거나 Bonjour 검색을 사용합니다.

### YouTube 정보가 표시되지 않음

- Safari에서 YouTube 또는 YouTube Music 탭을 열어 둡니다.
- macOS 설정에서 PadDeckAgent의 Safari 자동화 권한을 확인합니다.
- Safari의 Apple Events JavaScript 실행 관련 개발자 설정을 확인합니다.

### LaunchAgent가 실행되지 않음

- plist 안의 바이너리 절대 경로가 실제 릴리스 빌드 위치와 같은지 확인합니다.
- `/tmp/PadDeckAgent.out.log`와 `/tmp/PadDeckAgent.err.log`를 확인합니다.
- `launchctl print "gui/$(id -u)/dev.codex.PadDeckAgent"`로 상태를 확인합니다.

## 개발 확인

```sh
cd MacAgent
swift build
curl http://127.0.0.1:17321/health
```

iPad 앱은 `App/project.yml`을 기준으로 프로젝트를 다시 생성한 뒤 실제 기기와 시뮬레이터에서 세로·가로 레이아웃, Bonjour 연결, 권한 거부 상태를 함께 확인하는 것이 좋습니다.

