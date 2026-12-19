#!/bin/zsh
# SPDX-License-Identifier: MIT
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: SPARKLE_BIN=/path/to/Sparkle/bin ./scripts/package_appcast.sh

Generate a signed dist/release/appcast.xml for the notarized arm64 release DMG.
SPARKLE_BIN must point to the official Sparkle tools directory.
The existing Sparkle Keychain account dev.micu.gemini.app is used for signing.
USAGE
}

if [[ $# -gt 0 ]]; then
    if [[ $# -eq 1 && ( "$1" == --help || "$1" == -h ) ]]; then
        usage
        exit 0
    fi
    usage >&2
    exit 2
fi

fail() {
    echo "Error: $*" >&2
    exit 1
}

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="${PROJECT_DIR}/dist/release"
INFO_PLIST="${PROJECT_DIR}/Resources/Info.plist"
APPCAST="${DIST_DIR}/appcast.xml"
ACCOUNT="dev.micu.gemini.app"
RELEASE_URL="https://github.com/TadFuji/micu-gemini/releases"
FEED_URL="${RELEASE_URL}/latest/download/appcast.xml"

[[ -d "${DIST_DIR}" ]] || fail 'Release directory is missing. Run scripts/package_dmg.sh first.'

[[ ! -e "${APPCAST}" && ! -L "${APPCAST}" ]] || fail 'appcast.xml already exists. Archive the existing feed before generating the current version.'

[[ -n "${SPARKLE_BIN:-}" ]] || fail 'Set SPARKLE_BIN to the official Sparkle tools directory.'
SIGN_UPDATE="${SPARKLE_BIN}/sign_update"
GENERATE_KEYS="${SPARKLE_BIN}/generate_keys"
[[ -x "${SIGN_UPDATE}" && -x "${GENERATE_KEYS}" ]] || fail 'Sparkle tools are missing or not executable.'

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${INFO_PLIST}")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${INFO_PLIST}")"
MINIMUM_SYSTEM="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "${INFO_PLIST}")"
BUNDLE_IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${INFO_PLIST}")"
PUBLIC_KEY="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "${INFO_PLIST}")"
CONFIGURED_FEED="$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "${INFO_PLIST}")"
[[ "${VERSION}" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail 'Invalid CFBundleShortVersionString.'
[[ "${BUILD}" =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] || fail 'Invalid CFBundleVersion.'
[[ "${MINIMUM_SYSTEM}" =~ '^[0-9]+(\.[0-9]+){0,2}$' ]] || fail 'Invalid LSMinimumSystemVersion.'
[[ "${BUNDLE_IDENTIFIER}" == "${ACCOUNT}" ]] || fail 'CFBundleIdentifier differs from the Sparkle account.'
[[ "${PUBLIC_KEY}" =~ '^[A-Za-z0-9+/]{43}=$' ]] || fail 'Invalid SUPublicEDKey.'
[[ "${CONFIGURED_FEED}" == "${FEED_URL}" ]] || fail 'SUFeedURL differs from the release feed URL.'

DMG_NAME="micu-gemini-v${VERSION}-macos-arm64.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"
[[ -f "${DMG_PATH}" && -f "${DMG_PATH}.sha256" ]] || fail 'Release DMG and its checksum are required.'
(
    cd "${DIST_DIR}"
    [[ "$(shasum -a 256 "${DMG_NAME}")" == "$(cat "${DMG_NAME}.sha256")" ]] || fail 'DMG checksum mismatch.'
)
codesign --verify --verbose=2 "${DMG_PATH}"
xcrun stapler validate "${DMG_PATH}"

# -p only reads an existing public key, so a missing account cannot create a new key.
KEYCHAIN_PUBLIC_KEY="$("${GENERATE_KEYS}" --account "${ACCOUNT}" -p)"
[[ "${KEYCHAIN_PUBLIC_KEY}" == "${PUBLIC_KEY}" ]] || fail 'The Keychain public key does not match SUPublicEDKey.'
SIGNATURE="$("${SIGN_UPDATE}" --account "${ACCOUNT}" -p "${DMG_PATH}")"
[[ "${SIGNATURE}" =~ '^[A-Za-z0-9+/]{86}==$' ]] || fail 'Sparkle did not return a valid EdDSA signature.'
"${SIGN_UPDATE}" --account "${ACCOUNT}" --verify "${DMG_PATH}" "${SIGNATURE}"
LENGTH="$(stat -f '%z' "${DMG_PATH}")"
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

STAGING_DIR="$(mktemp -d "${DIST_DIR}/.appcast.XXXXXXXX")"
STAGED_FEED="${STAGING_DIR}/appcast.xml"
trap 'rm -f "${STAGED_FEED}"; rmdir "${STAGING_DIR}"' EXIT
cat > "${STAGED_FEED}" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:atom="http://www.w3.org/2005/Atom">
    <channel>
        <title>micu Gemini updates</title>
        <link>${RELEASE_URL}</link>
        <description>micu Geminiの新しいバージョンをお届けします。</description>
        <sparkle:bundleIdentifier>${BUNDLE_IDENTIFIER}</sparkle:bundleIdentifier>
        <language>ja</language>
        <atom:link href="${FEED_URL}" rel="self" type="application/rss+xml" />
        <item>
            <title>micu Gemini ${VERSION}</title>
            <description>micu Gemini ${VERSION} にアップデートできます。</description>
            <link>${RELEASE_URL}/tag/v${VERSION}</link>
            <pubDate>${PUB_DATE}</pubDate>
            <sparkle:version>${BUILD}</sparkle:version>
            <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>${MINIMUM_SYSTEM}</sparkle:minimumSystemVersion>
            <enclosure url="${RELEASE_URL}/download/v${VERSION}/${DMG_NAME}" length="${LENGTH}" type="application/octet-stream" sparkle:edSignature="${SIGNATURE}" />
        </item>
    </channel>
</rss>
XML
"${SIGN_UPDATE}" --account "${ACCOUNT}" "${STAGED_FEED}"
"${SIGN_UPDATE}" --account "${ACCOUNT}" --verify "${STAGED_FEED}"
/usr/bin/xmllint --noout "${STAGED_FEED}"
chmod 644 "${STAGED_FEED}"
ln "${STAGED_FEED}" "${APPCAST}"
echo "Appcast ready: ${APPCAST}"
