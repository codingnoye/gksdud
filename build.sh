#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
team=$(tr -d '\n\r' < signing/developer-team-id)
# The team's Developer ID signs releases; a Mac without it in the keychain falls back to the self-signed identity.
developer_id() {
  security find-identity -v -p codesigning | sed -n -E "s/^ *[0-9]+\) ([0-9A-F]{40}) \"Developer ID Application: .* \($team\)\"$/\1/p" | head -1 || true
}
mode=${GKSDUD_SIGN_MODE:-$([[ -n $(developer_id) ]] && echo developer-id || echo local)}
# One app for every build; the app shows gksdud-DEV for a local build and gksdud-CAN for a canary release.
# Stable is for the stable and prerelease releases.
channel=${GKSDUD_CHANNEL:-dev}
[[ $channel =~ ^(dev|canary|stable)$ ]] || { echo 'GKSDUD_CHANNEL must be dev, canary or stable' >&2; exit 1; }
app=gksdud identifier=io.gksdud.inputswitch
# A local build numbers itself like the canary of its commit (scripts/resolve-release.rb): the highest prerelease or stable
# version before the commit, in four fields, and the commits since it.
if [[ $channel != stable && -z ${GKSDUD_APP_VERSION:-} ]]; then
  # A prerelease tag counts only with its stable release, as one pushed before it is refused.
  base=$({ git tag --list 'v[0-9]*' 2>/dev/null | sed 's/^/known /'; git tag --list 'v[0-9]*' --merged HEAD^ 2>/dev/null; } |
    awk '$1 == "known" { known[$2] = 1; next }
         /^v[0-9]+\.[0-9]+\.[0-9]+$/ { print substr($0, 2) ".0", $0 }
         /^v[0-9]+\.[0-9]+\.[0-9]+\.[1-9][0-9]*$/ { stable = $0; sub(/\.[0-9]+$/, "", stable); if (stable in known) print substr($0, 2), $0 }' |
    sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -1 || true)
  if [[ -n $base ]] && count=$(git rev-list --count "${base#* }..HEAD" 2>/dev/null); then GKSDUD_APP_VERSION=${base%% *}.$count; fi
fi
notary=()
if [[ -n "${GKSDUD_NOTARY_PROFILE:-}" ]]; then
  notary=(--keychain-profile "$GKSDUD_NOTARY_PROFILE")
elif [[ -n "${GKSDUD_NOTARY_KEY:-}" ]]; then
  notary=(--key "$GKSDUD_NOTARY_KEY" --key-id "${GKSDUD_NOTARY_KEY_ID:?Set the App Store Connect API key ID}" --issuer "${GKSDUD_NOTARY_ISSUER:?Set the App Store Connect issuer ID}")
fi
sign_args=()
case "$mode" in
  local)
    [[ -f signing/local-certificate.pem ]] || { echo 'Missing fixed signing certificate. Run signing/setup-local-signing.sh first.' >&2; exit 1; }
    fingerprint=$(openssl x509 -in signing/local-certificate.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
    [[ "$fingerprint" =~ ^[A-Fa-f0-9]{40}$ ]] || exit 1
    sign_args=(--sign "$fingerprint" --timestamp=none)
    ;;
  developer-id)
    identity=${GKSDUD_SIGN_IDENTITY:-$(developer_id)}
    [[ -n "$identity" ]] || { echo "No Developer ID Application identity of team $team. Set GKSDUD_SIGN_IDENTITY." >&2; exit 1; }
    # Notarization needs a secure timestamp; other builds skip the network call.
    timestamp=--timestamp=none
    [[ ${#notary[@]} -eq 0 ]] || timestamp=--timestamp
    sign_args=(--sign "$identity" "$timestamp")
    ;;
  ad-hoc)
    echo 'WARNING: ad-hoc signing does not preserve app identity across updates.' >&2
    sign_args=(--sign - --timestamp=none)
    ;;
  *) echo 'GKSDUD_SIGN_MODE must be local, developer-id, or ad-hoc' >&2; exit 1 ;;
esac
[[ ${#notary[@]} -eq 0 || $mode == developer-id ]] || { echo 'Notarization needs GKSDUD_SIGN_MODE=developer-id.' >&2; exit 1; }
# Apps up to 1.7.1 install only updates signed with the self-signed certificate, which they find by the old archive name.
# While they move to Developer ID, GKSDUD_SELF_SIGNED_COPY also writes the same app signed that way under that name.
if [[ -n ${GKSDUD_SELF_SIGNED_COPY:-} ]]; then
  [[ $mode == developer-id && -f signing/local-certificate.pem ]] ||
    { echo 'The self-signed copy needs GKSDUD_SIGN_MODE=developer-id and signing/local-certificate.pem.' >&2; exit 1; }
  self_signed=$(openssl x509 -in signing/local-certificate.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':')
fi
# The command-line tool inside is signed before the app, with an identifier of its own.
sign() {
  local requirement=()
  if [[ $mode == local ]]; then
    requirement=(--requirements "=designated => identifier \"$2\" and certificate leaf = H\"$fingerprint\"")
  fi
  codesign --force "${sign_args[@]}" ${requirement[@]+"${requirement[@]}"} --identifier "$2" --options runtime "$1"
}
output_dir=${GKSDUD_OUTPUT_DIR:-"$PWD/outputs"}
stage=$(mktemp -d /private/tmp/gksdud-build.XXXXXX)
mkdir -p "$stage/$app.app/Contents/MacOS" "$stage/$app.app/Contents/Helpers" "$stage/$app.app/Contents/Resources" "$output_dir"
swiftc -parse-as-library -D ICON_GENERATOR -module-cache-path "$stage/module-cache" Sources/App/UI/DudIcon.swift -o "$stage/icon-generator"
"$stage/icon-generator" "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$stage/$app.app/Contents/Resources/AppIcon.icns"
# The app is Sources/App and the command definitions it shares with the command-line tool in Sources/CLI.
sources=($(find Sources/App -name '*.swift' | sort) Sources/CLI/CLI.swift)
cli_sources=(Sources/CLI/*.swift)
# The self-tests, only in the test app.
test_sources=($(find tests/self-test -name '*.swift' | sort))
compile() { swiftc -swift-version 5 -O -module-cache-path "$stage/module-cache" -import-objc-header Sources/App/Bridge.h "$@" -framework AppKit -framework IOKit -framework ServiceManagement; }
for arch in arm64 x86_64; do
  compile "${sources[@]}" -target "$arch-apple-macos13.0" -o "$stage/gksdud-$arch"
  swiftc -swift-version 5 -O -parse-as-library -module-cache-path "$stage/module-cache" "${cli_sources[@]}" -target "$arch-apple-macos13.0" -o "$stage/cli-$arch"
done
lipo -create "$stage/gksdud-arm64" "$stage/gksdud-x86_64" -output "$stage/$app.app/Contents/MacOS/gksdud"
lipo -create "$stage/cli-arm64" "$stage/cli-x86_64" -output "$stage/$app.app/Contents/Helpers/gksdud"
cp Info.plist "$stage/$app.app/Contents/Info.plist"
[[ $channel == stable ]] || /usr/libexec/PlistBuddy -c "Add :GKSDUDChannel string $channel" "$stage/$app.app/Contents/Info.plist"
cp LICENSE "$stage/$app.app/Contents/Resources/LICENSE"
cp Resources/github.svg Resources/fairy.svg Resources/OCTICONS-LICENSE "$stage/$app.app/Contents/Resources/"
if [[ -n "${GKSDUD_APP_VERSION:-}" ]]; then
  [[ "$GKSDUD_APP_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+){0,2}$ ]] || exit 1
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $GKSDUD_APP_VERSION" "$stage/$app.app/Contents/Info.plist"
fi
if [[ -n "${GKSDUD_BUILD_NUMBER:-}" ]]; then
  [[ "$GKSDUD_BUILD_NUMBER" =~ ^[0-9]+$ ]] || exit 1
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $GKSDUD_BUILD_NUMBER" "$stage/$app.app/Contents/Info.plist"
fi
sign "$stage/$app.app/Contents/Helpers/gksdud" "$identifier.cli"
sign "$stage/$app.app" "$identifier"
codesign --verify --deep --strict "$stage/$app.app"
# The release app has no test code; the same bundle with the test modes compiled in (-D TESTS) runs them.
test_app="$stage/test/$app.app"
ditto "$stage/$app.app" "$test_app"
# Without the release binary, a failed test compile leaves no app that CI's crash diagnosis would launch.
rm "$test_app/Contents/MacOS/gksdud"
compile "${sources[@]}" "${test_sources[@]}" -D TESTS -target "$(uname -m)-apple-macos13.0" -o "$test_app/Contents/MacOS/gksdud"
sign "$test_app" "$identifier"
"$test_app/Contents/MacOS/gksdud" --self-test
# The command-line tool answers help without the app, and refuses wrong arguments before asking it.
"$stage/$app.app/Contents/Helpers/gksdud" help settings >/dev/null
if "$stage/$app.app/Contents/Helpers/gksdud" set no-such=on 2>/dev/null; then exit 1; else test $? -eq 2; fi
if "$stage/$app.app/Contents/Helpers/gksdud" --select-input-source; then exit 1; else test $? -eq 1; fi
if [[ -n ${self_signed:-} ]]; then
  copy="$stage/self-signed/$app.app"
  mkdir "$stage/self-signed"; ditto "$stage/$app.app" "$copy"
  sign_self_signed() {
    codesign --force --sign "$self_signed" --timestamp=none --identifier "$2" --options runtime \
      --requirements "=designated => identifier \"$2\" and certificate leaf = H\"$self_signed\"" "$1"
  }
  sign_self_signed "$copy/Contents/Helpers/gksdud" "$identifier.cli"
  sign_self_signed "$copy" "$identifier"
  codesign --verify --deep --strict "$copy"
fi
# Tries a command up to five times, waiting longer each time; for Apple's and hdiutil's passing failures.
retry() {
  local attempt
  for attempt in 1 2 3 4 5; do
    "$@" && return 0
    [[ -z ${retry_cleanup:-} ]] || $retry_cleanup
    [[ $attempt -lt 5 ]] && sleep $((attempt * 3))
  done
  return 1
}
# Notarizes a zip of the app or the disk image, and staples the ticket to the item.
notarize() {
  local result id
  result=$(xcrun notarytool submit "$1" "${notary[@]}" --wait --timeout 30m --output-format json) || true
  if [[ $(plutil -extract status raw - <<<"$result" 2>/dev/null) != Accepted ]]; then
    echo "Notarization failed: $result" >&2
    id=$(plutil -extract id raw - <<<"$result" 2>/dev/null) && xcrun notarytool log "$id" "${notary[@]}" >&2 || true
    exit 1
  fi
  retry xcrun stapler staple "$2"
}
if [[ ${#notary[@]} -gt 0 ]]; then
  ditto -c -k --keepParent --norsrc "$stage/$app.app" "$stage/notarize.zip"
  notarize "$stage/notarize.zip" "$stage/$app.app"
  spctl --assess --type execute -vv "$stage/$app.app"
fi
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$stage/$app.app/Contents/Info.plist")
ditto -c -k --keepParent --norsrc "$stage/$app.app" "$output_dir/$app-$version.zip"
[[ -z ${copy:-} ]] || ditto -c -k --keepParent --norsrc "$copy" "$output_dir/$app-$version-macos-universal.zip"
# The disk image to drag the app to Applications, with the window DiskImage.swift lays out on its volume.
swiftc -module-cache-path "$stage/module-cache" Sources/DiskImage/DiskImage.swift -o "$stage/disk-image"
mkdir "$stage/dmg"
ditto "$stage/$app.app" "$stage/dmg/$app.app"
ln -s /Applications "$stage/dmg/Applications"
"$stage/disk-image" background "$stage/dmg/.background.tiff"
cp "$stage/$app.app/Contents/Resources/AppIcon.icns" "$stage/dmg/.VolumeIcon.icns"
chflags hidden "$stage/dmg/.background.tiff" "$stage/dmg/.VolumeIcon.icns"
# The image is laid out mounted read-write, then compressed. Free space compresses to nothing, so it has room to spare.
size=$(( $(du -sk "$stage/dmg" | cut -f1) * 12 / 10240 + 16 ))m
image="$stage/layout.dmg"
# The image's disks while attached, mounted or not; a failed attach or detach can leave one attached.
disks() {
  hdiutil info | awk -v image="$image" '/^image-path/ { sub(/^image-path *: /, ""); current = ($0 == image) }
    current && /^\/dev\/disk[0-9]+[ \t]/ { print $1 }'
}
unmount() { local disk; for disk in $(disks); do hdiutil detach -quiet -force "$disk" || true; done; }
detach() { local disk; for disk in $(disks); do hdiutil detach -quiet "$disk" || return 1; done; }
layout_image() {
  hdiutil create -quiet -ov -volname "$app" -srcfolder "$stage/dmg" -fs HFS+ -format UDRW -size "$size" "$image" &&
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$stage/volume" "$image"
}
# hdiutil now and then finds an image busy; a failed attempt is detached before the next.
retry_cleanup=unmount retry layout_image
trap unmount EXIT
"$stage/disk-image" layout "$stage/volume"
rm -rf "$stage/volume/.fseventsd"
retry detach || unmount
if [[ -n $(disks) ]]; then echo "Cannot detach $image" >&2; exit 1; fi
trap - EXIT
retry_cleanup=unmount retry hdiutil convert -quiet -ov "$image" -format UDZO -o "$stage/$app.dmg"
codesign --force "${sign_args[@]}" --identifier "$identifier.dmg" "$stage/$app.dmg"
if [[ ${#notary[@]} -gt 0 ]]; then
  notarize "$stage/$app.dmg" "$stage/$app.dmg"
  spctl --assess --type open --context context:primary-signature -vv "$stage/$app.dmg"
fi
cp "$stage/$app.dmg" "$output_dir/$app-$version.dmg"
codesign -d -r- "$stage/$app.app"
echo "Built app: $stage/$app.app"
echo "Test app: $test_app"
