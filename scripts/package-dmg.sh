#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
out_dir="$root/build"
app="$out_dir/DeskSummoner.app"
dmg="$out_dir/DeskSummoner.dmg"
sums="$out_dir/SHA256SUMS.txt"

is_our_app() {
  local bundle="$1"
  [[ -d "$bundle" && -f "$bundle/Contents/Info.plist" ]] || return 1
  local ident
  ident="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$bundle/Contents/Info.plist" 2>/dev/null || true)"
  [[ "$ident" == "dev.summonping.desktop" ]]
}

detach_our_dmg() {
  local image="$1"
  local current=""
  local line=""
  local dev=""
  [[ -n "$image" ]] || return 0
  while IFS= read -r line; do
    if [[ "$line" == image-path* ]]; then
      current="$line"
    elif [[ "$line" == /dev/disk* && "$line" == *GUID_partition_scheme* ]]; then
      if [[ "$current" == *"$image"* ]]; then
        dev="${line%%[[:space:]]*}"
        hdiutil detach "$dev" >/dev/null 2>&1 || true
      fi
    fi
  done < <(hdiutil info 2>/dev/null || true)
}

verify_dmg() {
  local image="$1"
  local attempt=1
  while (( attempt <= 6 )); do
    if hdiutil verify "$image"; then
      detach_our_dmg "$image"
      return 0
    fi
    detach_our_dmg "$image"
    sleep 1
    attempt=$((attempt + 1))
  done
  return 1
}

if ! is_our_app "$app"; then
  echo "请先运行 ./scripts/build.sh 生成 build/DeskSummoner.app。" >&2
  exit 1
fi
if [[ ! -f "$root/LICENSE" || ! -f "$root/THIRD_PARTY_NOTICES.md" ]]; then
  echo "缺少 LICENSE 或 THIRD_PARTY_NOTICES.md。" >&2
  exit 1
fi

codesign --verify --deep --strict "$app"

tmp_root="${TMPDIR:-/tmp}"
tmp_root="${tmp_root%/}"
stage="$(mktemp -d "${tmp_root}/desksummoner-XXXXXX")"
cleanup() {
  detach_our_dmg "$dmg"
  if [[ -n "${stage:-}" && -d "$stage" && "$stage" == "${tmp_root}/desksummoner-"* ]]; then
    rm -rf "$stage"
  fi
}
trap cleanup EXIT

mkdir -p "$out_dir"
cp -R "$app" "$stage/DeskSummoner.app"
cp "$root/LICENSE" "$stage/LICENSE"
cp "$root/THIRD_PARTY_NOTICES.md" "$stage/THIRD_PARTY_NOTICES.md"
ln -s /Applications "$stage/Applications"

if [[ -e "$dmg" ]]; then
  detach_our_dmg "$dmg"
  rm -f "$dmg"
fi
hdiutil create -volname "DeskSummoner" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
verify_dmg "$dmg"
(
  cd "$out_dir"
  shasum -a 256 DeskSummoner.dmg > SHA256SUMS.txt
)
echo "Packed: $dmg"
echo "Checksums: $sums"
