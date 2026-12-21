#!/bin/bash
# Turns a built Helium.app into Argon.app, which runs next to official Helium
# with its own bundle id, profile directory, icon and local signature.
set -euo pipefail

_root_dir="$(dirname "$(dirname "$(greadlink -f "$0")")")"
_icon_dir="$_root_dir/resources/argon"
_name="${ARGON_NAME:-Argon}"
_bundle_id="${ARGON_BUNDLE_ID:-net.brumm.helium}"
_identity="${ARGON_SIGN_IDENTITY:-Apple Development}"

if [ $# -ne 2 ]; then
  echo "Usage: $0 <Helium.app> <Argon.app>" >&2
  exit 2
fi
_src="$1"
_dst="$2"
if [ -e "$_dst" ]; then
  echo "$_dst already exists" >&2
  exit 1
fi

cp -cR "$_src" "$_dst"

_plist="$_dst/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$_bundle_id" "$_plist"
plutil -replace CFBundleName -string "$_name" "$_plist"
plutil -replace CFBundleDisplayName -string "$_name" "$_plist"
plutil -replace CrProductDirName -string "$_bundle_id" "$_plist"
for _key in $(plutil -convert json -o - "$_plist" \
  | python3 -Ic 'import json, sys; print(*[k for k in json.load(sys.stdin) if k.startswith("SU")])'); do
  plutil -remove "$_key" "$_plist"
done

if [ "$(plutil -extract CFBundleIconName raw "$_plist")" != AppIcon ] \
  || [ "$(plutil -extract CFBundleIconFile raw "$_plist")" != app.icns ]; then
  echo "unexpected icon keys in $_plist" >&2
  exit 1
fi
find "$_dst" -type f -name Assets.car | while IFS= read -r _car; do
  cp "$_icon_dir/Assets.car" "$_car"
  cp "$_icon_dir/AppIcon.icns" "$(dirname "$_car")/app.icns"
done

rm -f "$_dst/Contents/embedded.provisionprofile"
xattr -cr "$_dst"
if security find-identity -v -p codesigning | grep -q "$_identity"; then
  codesign --force --deep --sign "$_identity" "$_dst"
else
  echo "warn: no '$_identity' signing identity; signing ad-hoc" >&2
  codesign --force --deep --sign - "$_dst"
fi
codesign --verify --deep --strict "$_dst"
