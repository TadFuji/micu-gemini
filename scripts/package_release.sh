#!/bin/zsh
# SPDX-License-Identifier: MIT
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: ./scripts/package_release.sh

Build, sign and notarize a clean Apple Silicon release of micu Gemini.
The ZIP and its SHA-256 checksum are written to dist/release/.

Environment variables:
  MICU_DEVELOPER_ID    Developer ID Application signing identity (auto-detected by default)
  MICU_NOTARY_PROFILE  Keychain profile for notarytool (default: micu-notary)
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

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
source "${SCRIPT_DIR}/micu_input_bundle.sh"
source "${SCRIPT_DIR}/sparkle_bundle.sh"
APP_NAME="micu-gemini"
INFO_PLIST="${PROJECT_DIR}/Resources/Info.plist"
ENTITLEMENTS_PATH="${PROJECT_DIR}/Resources/micu-gemini.entitlements"
ICON_PATH="${PROJECT_DIR}/Resources/AppIcon.icns"
DIST_DIR="${PROJECT_DIR}/dist/release"
NOTARY_PROFILE="${MICU_NOTARY_PROFILE:-micu-notary}"

for required_file in "${INFO_PLIST}" "${ENTITLEMENTS_PATH}" "${ICON_PATH}" \
    "${PROJECT_DIR}/LICENSE" "${PROJECT_DIR}/LICENSE-Gemini-Client"; do
    if [[ ! -f "${required_file}" ]]; then
        echo "Error: required file missing: ${required_file}" >&2
        exit 1
    fi
done

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${INFO_PLIST}")"
if [[ ! "${VERSION}" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
    echo "Error: invalid CFBundleShortVersionString: ${VERSION}" >&2
    exit 1
fi
ARCHIVE_NAME="${APP_NAME}-v${VERSION}-macos-arm64.zip"
CHECKSUM_NAME="${ARCHIVE_NAME}.sha256"
ARCHIVE_PATH="${DIST_DIR}/${ARCHIVE_NAME}"
CHECKSUM_PATH="${DIST_DIR}/${CHECKSUM_NAME}"

SIGN_IDENTITY="${MICU_DEVELOPER_ID:-$(security find-identity -v -p codesigning | awk -F '"' '/"Developer ID Application: / && !found {print $2; found=1}')}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
    echo 'Error: Developer ID Application signing identity not found. Set MICU_DEVELOPER_ID.' >&2
    exit 1
fi

if [[ -e "${ARCHIVE_PATH}" || -L "${ARCHIVE_PATH}" || -e "${CHECKSUM_PATH}" || -L "${CHECKSUM_PATH}" ]]; then
    echo "Error: release output already exists for ${VERSION}." >&2
    exit 1
fi

mkdir -p "${DIST_DIR}"
STAGING_ROOT="$(mktemp -d "${DIST_DIR}/.package.XXXXXXXX")"
trap '[[ ! -d "$STAGING_ROOT" ]] || /usr/bin/trash "$STAGING_ROOT"' EXIT
SCRATCH_DIR="${STAGING_ROOT}/swift-build"
STAGED_APP="${STAGING_ROOT}/${APP_NAME}.app"
STAGED_CONTENTS="${STAGED_APP}/Contents"
STAGED_MACOS="${STAGED_CONTENTS}/MacOS"
STAGED_RESOURCES="${STAGED_CONTENTS}/Resources"

cd "${PROJECT_DIR}"

build_args=(--scratch-path "${SCRATCH_DIR}" -c release --arch arm64
    -Xswiftc -debug-prefix-map -Xswiftc "${PROJECT_DIR}=."
    -Xcc "-fdebug-prefix-map=${PROJECT_DIR}=.")
echo "Building ${APP_NAME} (Release, Apple Silicon arm64)..."
swift build "${build_args[@]}"
BIN_DIR="$(swift build "${build_args[@]}" --show-bin-path)"

mkdir -p "${STAGED_MACOS}" "${STAGED_RESOURCES}"
cp "${BIN_DIR}/${APP_NAME}" "${STAGED_MACOS}/${APP_NAME}"
chmod +x "${STAGED_MACOS}/${APP_NAME}"
cp "${INFO_PLIST}" "${STAGED_CONTENTS}/Info.plist"
cp "${ICON_PATH}" "${STAGED_RESOURCES}/AppIcon.icns"
cp "${PROJECT_DIR}/LICENSE" "${PROJECT_DIR}/LICENSE-Gemini-Client" "${STAGED_RESOURCES}/"
assemble_micu_input "${STAGED_APP}" "${BIN_DIR}" "${PROJECT_DIR}"
assemble_sparkle "${STAGED_APP}" "${SCRATCH_DIR}"

# Strip debug information from both executables before signing either bundle.
for executable in "${STAGED_MACOS}/${APP_NAME}" \
    "${STAGED_CONTENTS}/Helpers/MicuGeminiInput.app/Contents/MacOS/MicuInput"; do
    /usr/bin/strip -S -x "${executable}"
    if [[ "$(/usr/bin/lipo -archs "${executable}")" != arm64 ]]; then
        echo "Error: expected arm64 executable: ${executable}" >&2
        exit 1
    fi
    # Avoid packaging local build paths, even in diagnostics or source locations.
    if LC_ALL=C grep -aEq '/Users/[^/]+/|/Volumes/[^/]+/coding/|/private/var/folders/' "${executable}"; then
        echo "Error: a local build path is present in ${executable}." >&2
        exit 1
    fi
done

echo 'Signing the input-method helper, Sparkle and application...'
sign_micu_input "${STAGED_APP}" "${SIGN_IDENTITY}" 1
sign_sparkle "${STAGED_APP}" "${SIGN_IDENTITY}" 1
codesign --force --options runtime --timestamp --entitlements "${ENTITLEMENTS_PATH}" \
    --sign "${SIGN_IDENTITY}" "${STAGED_APP}"
verify_micu_input "${STAGED_APP}"
verify_sparkle "${STAGED_APP}"
codesign --verify --deep --strict --verbose=2 "${STAGED_APP}"
"${STAGED_MACOS}/${APP_NAME}" --self-check

SUBMISSION_ZIP="${STAGING_ROOT}/submission.zip"
NOTARY_RESULT="${STAGING_ROOT}/notary-result.json"
ditto -c -k --sequesterRsrc --keepParent "${STAGED_APP}" "${SUBMISSION_ZIP}"
echo 'Submitting the signed application for notarization...'
if ! xcrun notarytool submit "${SUBMISSION_ZIP}" --keychain-profile "${NOTARY_PROFILE}" \
    --wait --output-format json > "${NOTARY_RESULT}"; then
    cat "${NOTARY_RESULT}" >&2
    exit 1
fi
cat "${NOTARY_RESULT}"
if [[ "$(/usr/bin/plutil -extract status raw -o - "${NOTARY_RESULT}")" != Accepted ]]; then
    echo 'Error: notarization was not accepted.' >&2
    exit 1
fi

xcrun stapler staple "${STAGED_APP}"
xcrun stapler validate "${STAGED_APP}"
codesign --verify --deep --strict --verbose=2 "${STAGED_APP}"
spctl --assess --type execute --verbose=2 "${STAGED_APP}"

# Recreate the archive after stapling so the distributed app includes its ticket.
ditto -c -k --sequesterRsrc --keepParent "${STAGED_APP}" "${STAGING_ROOT}/${ARCHIVE_NAME}"
(
    cd "${STAGING_ROOT}"
    unzip -tq "${ARCHIVE_NAME}"
    shasum -a 256 "${ARCHIVE_NAME}" > "${CHECKSUM_NAME}"
    shasum -a 256 -c "${CHECKSUM_NAME}"
)

# Hard links publish the completed files without overwriting an existing release.
ln "${STAGING_ROOT}/${ARCHIVE_NAME}" "${ARCHIVE_PATH}"
if ! ln "${STAGING_ROOT}/${CHECKSUM_NAME}" "${CHECKSUM_PATH}"; then
    /usr/bin/trash "${ARCHIVE_PATH}"
    exit 1
fi

echo 'Package ready:'
ls -lh "${ARCHIVE_PATH}" "${CHECKSUM_PATH}"
cat "${CHECKSUM_PATH}"
