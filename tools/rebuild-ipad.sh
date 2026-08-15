#!/bin/zsh
set -euo pipefail

PROJECT="/Users/yiseowon/Documents/Codex/2026-05-30/new-chat/PadDeck/App/PadDeck.xcodeproj"
DERIVED="/Users/yiseowon/Library/Developer/Xcode/DerivedData/PadDeck-fhwfmtjzgdfhsfdjhcgnilsuqftm"
LOG="$HOME/Library/Logs/PadDeckRebuild.log"

mkdir -p "$(dirname "$LOG")"
exec > >(tee "$LOG") 2>&1

echo "== PadDeck iPad Rebuild =="
date
echo

echo "Finding connected iPad..."
DEVICE_ID=$(
  xcrun xctrace list devices 2>/dev/null \
    | awk '/iPad/ && $0 !~ /Simulator/ {
        if (match($0, /\(([0-9A-Fa-f-]{20,})\)/)) {
          print substr($0, RSTART + 1, RLENGTH - 2);
          exit;
        }
      }'
)

if [[ -z "${DEVICE_ID:-}" ]]; then
  echo "No connected iPad found. Plug the iPad in and trust this Mac, then run again."
  osascript -e 'display dialog "연결된 iPad를 찾지 못했어. 케이블 연결/신뢰 설정 확인하고 다시 눌러줘." buttons {"OK"} default button "OK"'
  exit 1
fi

echo "Using iPad: $DEVICE_ID"
echo

echo "Building PadDeck..."
xcodebuild \
  -project "$PROJECT" \
  -scheme PadDeck \
  -destination "id=$DEVICE_ID" \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  build

APP_PATH="$DERIVED/Build/Products/Debug-iphoneos/PadDeck.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "Built app not found: $APP_PATH"
  osascript -e 'display dialog "빌드는 끝났는데 PadDeck.app을 찾지 못했어. 로그를 확인해줘." buttons {"OK"} default button "OK"'
  exit 1
fi

echo
echo "Installing PadDeck..."
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH"

echo
echo "Done."
osascript -e 'display notification "iPad에 PadDeck 재빌드/설치 완료" with title "PadDeck Rebuild"'
