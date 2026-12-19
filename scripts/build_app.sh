#!/bin/zsh
# SPDX-License-Identifier: MIT
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./scripts/build_app.sh [OPTIONS]

Build dist/micu-gemini.app (Release) and sign it with Hardened Runtime.

Options:
  --adhoc       Force ad-hoc signing (skips Apple Development lookup; useful
                for CI or cert-free local builds). Disables library validation
                for the ad-hoc host so it can load Sparkle.
  -h, --help    Show this help message and exit.

Environment variables:
  MICU_SIGN_IDENTITY     Override the Apple Development certificate name.
  MICU_ALLOW_ADHOC_SIGN  Set to 1 to fall back to ad-hoc signing when no
                         Apple Development certificate is found.
EOF
}

FORCE_ADHOC=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --adhoc)
            FORCE_ADHOC=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
source "${SCRIPT_DIR}/micu_input_bundle.sh"
source "${SCRIPT_DIR}/sparkle_bundle.sh"
APP_NAME="micu-gemini"
FINAL_BUNDLE="${PROJECT_DIR}/dist/${APP_NAME}.app"
mkdir -p "${PROJECT_DIR}/.build/gemini-bundles"
STAGING_DIR="$(mktemp -d "${PROJECT_DIR}/.build/gemini-bundles/build.XXXXXXXX")"
APP_BUNDLE="${STAGING_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ENTITLEMENTS_PATH="${PROJECT_DIR}/Resources/micu-gemini.entitlements"

cd "${PROJECT_DIR}"

echo "Building ${APP_NAME} (Release)..."
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
EXECUTABLE_PATH="${BIN_DIR}/${APP_NAME}"

if [[ ! -x "${EXECUTABLE_PATH}" ]]; then
    echo "Error: Executable not found at ${EXECUTABLE_PATH}" >&2
    exit 1
fi

if [[ ! -f "${ENTITLEMENTS_PATH}" ]]; then
    echo "Error: Entitlements file not found at ${ENTITLEMENTS_PATH}" >&2
    exit 1
fi

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${EXECUTABLE_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"
cp "${PROJECT_DIR}/Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"

ICON_PATH="${PROJECT_DIR}/Resources/AppIcon.icns"
if [[ ! -f "${ICON_PATH}" ]]; then
    echo "AppIcon.icns not found; generating via scripts/generate_icon.swift..."
    swift "${PROJECT_DIR}/scripts/generate_icon.swift"
fi
cp "${ICON_PATH}" "${RESOURCES_DIR}/AppIcon.icns"

cp LICENSE LICENSE-Gemini-Client "${RESOURCES_DIR}/"
assemble_micu_input "${APP_BUNDLE}" "${BIN_DIR}" "${PROJECT_DIR}"
assemble_sparkle "${APP_BUNDLE}" "${PROJECT_DIR}/.build"

sign_adhoc_app() {
    # Ad-hoc signatures have no Team ID for Hardened Runtime library validation.
    local adhoc_entitlements="${STAGING_DIR}/adhoc.entitlements"
    cp "${ENTITLEMENTS_PATH}" "${adhoc_entitlements}"
    /usr/libexec/PlistBuddy -c "Set :com.apple.security.cs.disable-library-validation true" "${adhoc_entitlements}" 2>/dev/null || \
        /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "${adhoc_entitlements}"
    sign_micu_input "${APP_BUNDLE}" -
    sign_sparkle "${APP_BUNDLE}" -
    codesign --force --options runtime --entitlements "${adhoc_entitlements}" --sign - "${APP_BUNDLE}"
    rm "${adhoc_entitlements}"
}

if [[ "${FORCE_ADHOC}" == "1" ]]; then
    echo "Signing ${APP_BUNDLE} with ad-hoc signature (--adhoc, Hardened Runtime)..."
    sign_adhoc_app
else
    SIGN_IDENTITY="${MICU_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1 || true)}"

    if [[ -n "${SIGN_IDENTITY}" ]]; then
        sign_micu_input "${APP_BUNDLE}" "${SIGN_IDENTITY}"
        sign_sparkle "${APP_BUNDLE}" "${SIGN_IDENTITY}"
        echo "Signing ${APP_BUNDLE} with Apple Development (Hardened Runtime)..."
        codesign --force --options runtime --entitlements "${ENTITLEMENTS_PATH}" --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
    elif [[ "${MICU_ALLOW_ADHOC_SIGN:-0}" == "1" ]]; then
        echo "Warning: No Apple Development certificate found. Signing ${APP_BUNDLE} with ad-hoc signature (MICU_ALLOW_ADHOC_SIGN=1)." >&2
        sign_adhoc_app
    else
        echo "Error: Apple Development signing certificate not found." >&2
        echo "TCC 権限を安定維持するため、証明書名を指定してビルドしてください（例: MICU_SIGN_IDENTITY=\"Apple Development: ...\"）。" >&2
        echo "開発用の一時 ad-hoc 署名を許可する場合のみ MICU_ALLOW_ADHOC_SIGN=1 または --adhoc を指定してください。" >&2
        exit 1
    fi
fi

verify_micu_input "${APP_BUNDLE}"
verify_sparkle "${APP_BUNDLE}"
codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
codesign -dvvv "${APP_BUNDLE}" 2>&1 | grep -E "^Identifier=|Signature=|flags=" || true

# Only publish after the new bundle passes signature verification.
if [[ -L "${FINAL_BUNDLE}" ]]; then
    echo "シンボリックリンクを保護するため、ビルド先を変更しません: ${FINAL_BUNDLE}" >&2
    exit 1
fi
if [[ -e "${FINAL_BUNDLE}" ]]; then
    if /usr/bin/pgrep -f "^${FINAL_BUNDLE}/Contents/MacOS/${APP_NAME}([[:space:]]|$)" >/dev/null; then
        echo "起動中のアプリを保護するため、ビルド先を変更しません: ${FINAL_BUNDLE}" >&2
        exit 1
    fi
    BACKUP_DIR="$(mktemp -d "${PROJECT_DIR}/.build/gemini-bundles/previous.XXXXXXXX")"
    mv "${FINAL_BUNDLE}" "${BACKUP_DIR}/${APP_NAME}.app"
    echo "Previous bundle saved: ${BACKUP_DIR}/${APP_NAME}.app"
fi
mkdir -p "${PROJECT_DIR}/dist"
mv "${APP_BUNDLE}" "${FINAL_BUNDLE}"
echo "Build complete: ${FINAL_BUNDLE}"
