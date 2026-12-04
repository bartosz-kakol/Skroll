#!/bin/bash
#
# Prepares a Skroll release for Sparkle. See "Releasing" in CLAUDE.md for the whole flow.
#
#   scripts/release.sh path/to/Skroll.app [notes.md]
#       Checks the exported app (Developer ID, notarized, right update key),
#       puts it in a signed and notarized disk image in
#       build/release/v<version>/ and adds that to appcast.xml.
#
#   scripts/release.sh --verify
#       Checks that the newest download in appcast.xml is live on GitHub and
#       matches the disk image that was signed. Run it after publishing the GitHub
#       release and before pushing appcast.xml.
#
#   scripts/release.sh --dmg path/to/Skroll.app
#       Builds an unsigned disk image in build/dmg-preview/ and opens it, to
#       check the window's layout after changing it.
#
#   scripts/release.sh --sparkle-bin
#       Prints the folder with Sparkle's tools (generate_keys and others),
#       fetching them first if needed.
#
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
APPCAST="$ROOT/appcast.xml"
BUNDLE_ID="pl.bartekk.Skroll"
# The notarytool credentials saved in the Keychain under this name.
NOTARY_PROFILE=${SKROLL_NOTARY_PROFILE:-Skroll}
DMGBUILD_VERSION="1.6.5"

fail() {
    echo "error: $*" >&2
    exit 1
}

step() {
    echo "==> $*"
}

plist_value() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null
}

# The newest item in appcast.xml as "<build> <url> <length>", or nothing.
newest_item() {
    [[ -f "$APPCAST" ]] || return 0
    /usr/bin/python3 -I - "$APPCAST" <<'EOF'
import sys
import xml.etree.ElementTree as ET
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = ET.parse(sys.argv[1]).getroot().findall("./channel/item")
if items:
    item = max(items, key=lambda i: int(i.findtext(SPARKLE + "version")))
    enclosure = item.find("enclosure")
    print(item.findtext(SPARKLE + "version"), enclosure.get("url"), enclosure.get("length"))
EOF
}

# Sparkle's command-line tools, from the same package version the app uses.
sparkle_bin() {
    local packages="$ROOT/build/SourcePackages"
    local bin="$packages/artifacts/sparkle/Sparkle/bin"
    if [[ ! -x "$bin/generate_appcast" ]]; then
        step "Fetching Sparkle's tools" >&2
        xcodebuild -resolvePackageDependencies \
            -project "$ROOT/Skroll.xcodeproj" \
            -clonedSourcePackagesDirPath "$packages" >/dev/null
    fi
    [[ -x "$bin/generate_appcast" ]] || fail "Sparkle's tools were not found in $bin"
    echo "$bin"
}

# dmgbuild, which lays out the disk image's window without scripting Finder.
# It lives in its own Python environment under build/.
dmgbuild_bin() {
    local env="$ROOT/build/dmgbuild"
    local bin="$env/bin/dmgbuild"
    local installed
    installed=$("$env/bin/pip" show dmgbuild 2>/dev/null | sed -n 's/^Version: //p' || true)
    if [[ ! -x "$bin" || "$installed" != "$DMGBUILD_VERSION" ]]; then
        step "Installing dmgbuild $DMGBUILD_VERSION" >&2
        rm -rf "$env"
        /usr/bin/python3 -m venv "$env" >&2
        "$env/bin/pip" install --disable-pip-version-check -q "dmgbuild==$DMGBUILD_VERSION" >&2
    fi
    [[ -x "$bin" ]] || fail "dmgbuild was not installed in $env"
    echo "$bin"
}

# make_dmg <app> <dmg>: the app next to an Applications link, over the
# background in branding/. Layout: scripts/dmg-settings.py.
make_dmg() {
    local bin
    bin=$(dmgbuild_bin)
    rm -f "$2"
    "$bin" \
        -s "$ROOT/scripts/dmg-settings.py" \
        -D app="$1" \
        -D background="$ROOT/branding/dmg-background.tiff" \
        Skroll "$2" 2> >(grep -v 'is deprecated' >&2) >/dev/null
}

preview() {
    local app=${1%/}
    [[ -d "$app" && "$app" == *.app ]] || fail "$app is not an app bundle"
    local dmg="$ROOT/build/dmg-preview/Skroll.dmg"
    mkdir -p "$(dirname "$dmg")"
    # A volume that is still mounted would open instead of the new one.
    hdiutil detach /Volumes/Skroll -quiet 2>/dev/null || true
    step "Building $dmg"
    make_dmg "$app" "$dmg"
    open "$dmg"
}

verify() {
    local newest
    newest=$(newest_item)
    [[ -n "$newest" ]] || fail "appcast.xml has no releases"
    read -r build url length <<<"$newest"

    step "Checking $url"
    local headers status size
    headers=$(curl -sIL "$url")
    status=$(grep -i '^HTTP/' <<<"$headers" | tail -1 | awk '{print $2}')
    size=$(grep -i '^content-length:' <<<"$headers" | tail -1 | awk '{print $2}' | tr -d '\r')
    [[ "$status" == 200 ]] || fail "the download answers HTTP $status. Is the GitHub release published, with the disk image attached under exactly that name?"
    [[ "$size" == "$length" ]] || fail "the download is $size bytes, but appcast.xml signed $length bytes. Upload the disk image from build/release/ again."

    echo
    echo "Build $build is live. Commit and push appcast.xml to the default branch to offer it to everyone:"
    echo "    git add appcast.xml && git commit -m \"Appcast: build $build\" && git push"
}

prepare() {
    local app=${1%/}
    local notes=${2:-}
    [[ -d "$app" && "$app" == *.app ]] || fail "$app is not an app bundle"
    [[ -z "$notes" || -f "$notes" ]] || fail "$notes does not exist"
    if [[ -n "$notes" && "$notes" != *.md && "$notes" != *.html ]]; then
        fail "release notes must be a .md or .html file"
    fi

    [[ "$(plist_value "$app" CFBundleIdentifier)" == "$BUNDLE_ID" ]] || fail "$app is not Skroll"
    local version build feed key
    version=$(plist_value "$app" CFBundleShortVersionString)
    build=$(plist_value "$app" CFBundleVersion)
    feed=$(plist_value "$app" SUFeedURL)
    key=$(plist_value "$app" SUPublicEDKey)
    [[ "$build" =~ ^[0-9]+$ ]] || fail "the build number ($build) must be a whole number; Sparkle compares it to find newer versions"

    # https://raw.githubusercontent.com/<owner>/<repo>/HEAD/appcast.xml
    local repository
    repository=$(sed -En 's#^https://raw\.githubusercontent\.com/([^/]+/[^/]+)/.*#\1#p' <<<"$feed")
    [[ -n "$repository" && "$repository" != OWNER/* ]] \
        || fail "SUFeedURL is $feed. Set SKROLL_GITHUB_REPOSITORY in the project's build settings."

    step "Skroll $version (build $build) for github.com/$repository"

    step "Checking the signature"
    codesign --verify --deep --strict "$app" || fail "the code signature is broken"
    local identity
    identity=$(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p')
    [[ -n "$identity" ]] \
        || fail "the app is not signed with a Developer ID. Export it from the Organizer with Direct Distribution."
    xcrun stapler validate "$app" >/dev/null 2>&1 \
        || fail "the app has no notarization ticket. Wait for notarization to finish in the Organizer, then export again."
    spctl --assess --type execute "$app" 2>/dev/null || fail "Gatekeeper rejects the app"

    local bin
    bin=$(sparkle_bin)

    step "Checking the update key"
    local keychain_key
    keychain_key=$("$bin/generate_keys" -p 2>/dev/null) \
        || fail "no Sparkle signing key in your Keychain. See \"Releasing\" in CLAUDE.md, \"One-time setup\"."
    [[ "$key" == "$keychain_key" ]] \
        || fail "the app's SUPublicEDKey does not match the key in your Keychain, so installed copies would reject this update"

    local newest
    newest=$(newest_item)
    if [[ -n "$newest" ]]; then
        read -r newest_build _ _ <<<"$newest"
        (( build > newest_build )) \
            || fail "build $build is not newer than build $newest_build in appcast.xml. Raise CURRENT_PROJECT_VERSION."
    fi

    step "Checking the notarization credentials"
    xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
        || fail "no notarytool credentials named \"$NOTARY_PROFILE\" in your Keychain. See \"Releasing\" in CLAUDE.md, \"One-time setup\"."

    local work="$ROOT/build/release/v$version"
    local archive="Skroll-$version.dmg"
    local dmg="$work/$archive"
    rm -rf "$work"
    mkdir -p "$work"

    step "Building $archive"
    make_dmg "$app" "$dmg"
    codesign --sign "$identity" --timestamp "$dmg"

    # Apple asks for the outermost container to be notarized: Gatekeeper
    # checks the disk image itself when it is opened.
    step "Notarizing $archive (this takes a few minutes)"
    local result status
    result=$(xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json) || true
    status=$(/usr/bin/python3 -I -c '
import json, sys
try:
    print(json.load(sys.stdin).get("status", ""))
except ValueError:
    print("")
' <<<"$result")
    if [[ "$status" != Accepted ]]; then
        echo "$result" >&2
        fail "notarization ended with status \"$status\". See the log: xcrun notarytool log <id> --keychain-profile $NOTARY_PROFILE"
    fi
    xcrun stapler staple -q "$dmg" || fail "stapling the notarization ticket failed"
    spctl --assess --type open --context context:primary-signature "$dmg" 2>/dev/null \
        || fail "Gatekeeper rejects the disk image"
    if [[ -n "$notes" ]]; then
        cp "$notes" "$work/Skroll-$version.${notes##*.}"
    fi
    if [[ -f "$APPCAST" ]]; then
        cp "$APPCAST" "$work/appcast.xml"
    fi

    step "Updating appcast.xml"
    # The work folder holds only the new disk image, so earlier entries keep their own
    # download URLs and no delta updates are made. generate_appcast mounts the
    # disk image with hdiutil options that macOS warns are deprecated; the
    # warning is harmless, so it is hidden like dmgbuild's.
    "$bin/generate_appcast" \
        --download-url-prefix "https://github.com/$repository/releases/download/v$version/" \
        --link "https://github.com/$repository" \
        --embed-release-notes \
        "$work" 2> >(grep -v 'is deprecated' >&2)
    # generate_appcast leaves an entry unsigned, without a word, when the
    # app's SUPublicEDKey differs from the signing key. Installed copies
    # would refuse such an update.
    grep -q "/$archive\".*sparkle:edSignature=" "$work/appcast.xml" \
        || fail "generate_appcast did not sign $archive"
    cp "$work/appcast.xml" "$APPCAST"

    cat <<EOF

Ready. Next:
  1. Tag and publish the GitHub release v$version, attaching
       $work/$archive
     under exactly that name.
  2. Run scripts/release.sh --verify
  3. Commit and push appcast.xml to the default branch. Installed copies see the update
     on their next check.
EOF
}

case "${1:-}" in
    --verify) verify ;;
    --dmg) preview "${2:-}" ;;
    --sparkle-bin) sparkle_bin ;;
    "" | -h | --help) awk 'NR > 2 && !/^#/ { exit } NR > 2' "$0" | sed 's/^# \{0,1\}//' ;;
    *) prepare "$@" ;;
esac
