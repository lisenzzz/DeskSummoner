#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$root"

clt_swiftc="/Library/Developer/CommandLineTools/usr/bin/swiftc"
clt_sdk="/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk"
if [[ ! -x "$clt_swiftc" ]]; then
  echo "需要 Xcode Command Line Tools 中的 swiftc。" >&2
  exit 1
fi
if [[ ! -d "$clt_sdk" ]]; then
  echo "需要 Command Line Tools 提供的 macOS SDK。" >&2
  exit 1
fi

is_our_app() {
  local app="$1"
  [[ -d "$app" && -f "$app/Contents/Info.plist" ]] || return 1
  local ident
  ident="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$ident" == "dev.summonping.desktop" ]]
}

tmp_root="${TMPDIR:-/tmp}"
tmp_root="${tmp_root%/}"
stage="$(mktemp -d "${tmp_root}/desksummoner-XXXXXX")"
cleanup() {
  if [[ -n "${stage:-}" && -d "$stage" && "$stage" == "${tmp_root}/desksummoner-"* ]]; then
    rm -rf "$stage"
  fi
}
trap cleanup EXIT

arch="$(uname -m)"
target="${arch}-apple-macos13.0"
out_dir="$root/build"
app="$out_dir/DeskSummoner.app"
cache="$stage/swift-cache"

plist_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' desktop/native/Info.plist)"
if [[ "$plist_id" != "dev.summonping.desktop" ]]; then
  echo "CFBundleIdentifier 必须保持 dev.summonping.desktop。" >&2
  exit 1
fi

staged_app="$stage/DeskSummoner.app"
res="$staged_app/Contents/Resources/App"
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources" \
  "$res/desktop/native" "$res/desktop/ui" "$res/desktop/prototype" "$res/desktop/assets/icons" \
  "$res/summon-studio/audio" "$res/summon-studio/scenes" "$res/summon-studio/assets" \
  "$cache" "$out_dir"

cp desktop/native/Info.plist "$staged_app/Contents/Info.plist"
if [[ -f desktop/DeskSummoner.icns ]]; then
  cp desktop/DeskSummoner.icns "$staged_app/Contents/Resources/DeskSummoner.icns"
  /usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string DeskSummoner' "$staged_app/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c 'Set :CFBundleIconFile DeskSummoner' "$staged_app/Contents/Info.plist"
fi
cp desktop/native/index.html desktop/native/native.js desktop/native/native.css desktop/native/demo-plan.js "$res/desktop/native/"
cp desktop/ui/*.js desktop/ui/*.css "$res/desktop/ui/"
cp desktop/prototype/select.js desktop/prototype/fx-host.js "$res/desktop/prototype/"
cp desktop/assets/icons/*.png "$res/desktop/assets/icons/"
cp summon-studio/*.js summon-studio/*.css "$res/summon-studio/"
cp summon-studio/audio/*.js "$res/summon-studio/audio/"
cp summon-studio/scenes/*.js "$res/summon-studio/scenes/"
cp summon-studio/assets/*.png "$res/summon-studio/assets/"

"$clt_swiftc" -O -swift-version 5 -target "$target" -sdk "$clt_sdk" \
  -module-cache-path "$cache" \
  -framework AppKit -framework WebKit -framework ScreenCaptureKit -framework Carbon \
  -framework ApplicationServices -framework AVFoundation -framework AudioToolbox \
  -framework ServiceManagement -framework UniformTypeIdentifiers \
  desktop/native/DesktopTargets.swift \
  desktop/native/WindowPreviews.swift \
  desktop/native/DesktopActionModels.swift \
  desktop/native/DesktopWindowController.swift \
  desktop/native/ChromeTabMergeAdapter.swift \
  desktop/native/SafariTabMergeAdapter.swift \
  desktop/native/DesktopActions.swift \
  desktop/native/SummonResultToast.swift \
  desktop/native/AppSettings.swift \
  desktop/native/HotkeyManager.swift \
  desktop/native/LoginItemController.swift \
  desktop/native/SettingsWindow.swift \
  desktop/native/ClickCueBank.swift \
  desktop/native/DemoAudioBank.swift \
  desktop/native/DemoIconProvider.swift \
  desktop/native/RecordingDemo.swift \
  desktop/native/RecordingDemoHost.swift \
  desktop/qa/settings/SettingsChecks.swift \
  desktop/native/main.swift \
  -o "$staged_app/Contents/MacOS/DeskSummoner"

codesign --force --sign - --identifier dev.summonping.desktop "$staged_app"
codesign --verify --deep --strict "$staged_app"

if [[ -e "$app" ]]; then
  if ! is_our_app "$app"; then
    echo "build/DeskSummoner.app 不是本项目产物，拒绝覆盖。" >&2
    exit 1
  fi
  rm -rf "$app"
fi
mv "$staged_app" "$app"
trap - EXIT
cleanup
echo "Built: $app"
