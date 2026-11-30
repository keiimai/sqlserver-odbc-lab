#!/bin/sh
# --- RStudio Server のログイン設定を選んで起動する（対：Python の tools/start-analysis.sh、README.md「使い方」）---
set -eu
if [ "${LAB_BROWSER_NO_AUTH:-0}" = 1 ]; then
    export DISABLE_AUTH=true
elif [ -z "${PASSWORD:-}" ]; then
    printf '%s\n' '認証付きで起動するには LAB_RSTUDIO_PASSWORD を設定してください。' >&2
    exit 1
fi
exec "$@"
