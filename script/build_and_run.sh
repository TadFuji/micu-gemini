#!/bin/bash
set -euo pipefail
MODE="${1:-run}"
APP_NAME="micu-gemini"
BUNDLE_ID="dev.micu.gemini.app"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
case "$MODE" in
    run|--debug|--logs|--telemetry|--verify) ;;
    *) echo "Usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac
# Never terminate another edition. User dictation history is held only in memory.
if /usr/bin/pgrep -x "$APP_NAME" >/dev/null; then
    echo "録音と履歴を保護するため、起動中の micu Gemini を終了してから再実行してください。" >&2
    exit 1
fi
./scripts/build_app.sh
"$APP_BINARY" --self-check
case "$MODE" in
    run) /usr/bin/open -n "$APP_BUNDLE" ;;
    --debug) /usr/bin/lldb -- "$APP_BINARY" ;;
    --logs) /usr/bin/open -n "$APP_BUNDLE"; /usr/bin/log stream --style compact --predicate "process == \"$APP_NAME\"" ;;
    --telemetry) /usr/bin/open -n "$APP_BUNDLE"; /usr/bin/log stream --style compact --predicate "subsystem == \"$BUNDLE_ID\"" ;;
    --verify)
        /usr/bin/open -n "$APP_BUNDLE"
        sleep 2
        /usr/bin/pgrep -x "$APP_NAME" >/dev/null
        echo "Running $APP_BUNDLE"
        ;;
esac
