#!/bin/zsh
# SPDX-License-Identifier: MIT
# Sourced by the packaging scripts.
assemble_sparkle() {
    local app="$1" scratch="$2"
    local -a artifacts=("${scratch}"/artifacts/*/Sparkle(N/))
    if [[ ${#artifacts[@]} != 1 ]]; then
        echo "Error: expected one downloaded SwiftPM Sparkle artifact in ${scratch}" >&2
        return 1
    fi

    local artifact="${artifacts[1]}"
    local framework="${artifact}/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
    if [[ ! -x "${framework}/Sparkle" || ! -f "${artifact}/LICENSE" ]]; then
        echo "Error: incomplete Sparkle binary artifact" >&2
        return 1
    fi

    mkdir -p "${app}/Contents/Frameworks"
    /usr/bin/ditto "${framework}" "${app}/Contents/Frameworks/Sparkle.framework"
    cp "${artifact}/LICENSE" "${app}/Contents/Resources/LICENSE-Sparkle"
}

sign_sparkle() {
    local app="$1" identity="$2" timestamp="${3:-0}"
    local framework="${app}/Contents/Frameworks/Sparkle.framework"
    local version="${framework}/Versions/Current"
    local -a args=(--force --options runtime)
    [[ "$timestamp" == 1 ]] && args+=(--timestamp)

    codesign "${args[@]}" --sign "$identity" "${version}/XPCServices/Installer.xpc"
    codesign "${args[@]}" --preserve-metadata=entitlements --sign "$identity" "${version}/XPCServices/Downloader.xpc"
    codesign "${args[@]}" --sign "$identity" "${version}/Autoupdate"
    codesign "${args[@]}" --sign "$identity" "${version}/Updater.app"
    codesign "${args[@]}" --sign "$identity" "${framework}"
}

verify_sparkle() {
    local app="$1"
    local framework="${app}/Contents/Frameworks/Sparkle.framework"
    local executable="${app}/Contents/MacOS/micu-gemini"

    [[ -L "${framework}/Versions/Current" && -L "${framework}/Sparkle" && -L "${framework}/Resources" &&
       -f "${app}/Contents/Resources/LICENSE-Sparkle" ]] || {
        echo "Error: incomplete Sparkle framework bundle" >&2
        return 1
    }
    if ! /usr/bin/otool -L "${executable}" | grep -F '@rpath/Sparkle.framework/Versions/B/Sparkle' >/dev/null; then
        echo "Error: Sparkle framework is not linked" >&2
        return 1
    fi
    if ! /usr/bin/otool -l "${executable}" | grep -F 'path @executable_path/../Frameworks ' >/dev/null; then
        echo "Error: Sparkle framework runpath missing" >&2
        return 1
    fi
    codesign --verify --deep --strict --verbose=2 "${framework}"
}
