#!/bin/zsh
# SPDX-License-Identifier: MIT
# Sourced by the packaging scripts.
assemble_micu_input() {
    local app="$1" bin="$2" project="$3"
    local contents="${app}/Contents/Helpers/MicuGeminiInput.app/Contents"
    [[ -x "${bin}/MicuInput" ]] || { echo "Error: MicuInput executable missing: ${bin}/MicuInput" >&2; return 1; }
    [[ -f "${project}/Resources/MicuInput-Info.plist" ]] || { echo "Error: MicuInput Info.plist missing" >&2; return 1; }
    mkdir -p "${contents}/MacOS" "${contents}/Resources"
    cp "${bin}/MicuInput" "${contents}/MacOS/MicuInput"
    chmod +x "${contents}/MacOS/MicuInput"
    cp "${project}/Resources/MicuInput-Info.plist" "${contents}/Info.plist"
    cp "${project}/Resources/AppIcon.icns" "${contents}/Resources/AppIcon.icns"
}
sign_micu_input() {
    local app="$1" identity="$2" timestamp="${3:-0}"
    local helper="${app}/Contents/Helpers/MicuGeminiInput.app"
    local -a args=(--force --options runtime)
    [[ "$timestamp" == 1 ]] && args+=(--timestamp)
    codesign "${args[@]}" --sign "$identity" "$helper"
}
verify_micu_input() {
    local helper="$1/Contents/Helpers/MicuGeminiInput.app"
    [[ -x "${helper}/Contents/MacOS/MicuInput" && -f "${helper}/Contents/Info.plist" && -f "${helper}/Contents/Resources/AppIcon.icns" ]] || { echo "Error: incomplete MicuInput bundle" >&2; return 1; }
    codesign --verify --strict --verbose=2 "$helper"
}
