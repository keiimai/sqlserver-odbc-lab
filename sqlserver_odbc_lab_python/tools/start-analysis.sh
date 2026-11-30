#!/bin/sh
# --- JupyterLab のログイン設定を選んで起動する（対：R の tools/start-analysis.sh、README.md「使い方」）---
set -eu
set --
if [ "${LAB_BROWSER_NO_AUTH:-0}" = 1 ]; then
    set -- --IdentityProvider.token= --PasswordIdentityProvider.hashed_password=
elif [ -z "${JUPYTER_TOKEN:-}" ]; then
    printf '%s\n' '認証付きで起動するには LAB_JUPYTER_TOKEN を設定してください。' >&2
    exit 1
fi
exec jupyter lab --ip=0.0.0.0 --port=8888 --no-browser --allow-root \
    --ServerApp.root_dir=/home/lab/sqlserver_odbc_lab/sqlserver_odbc_lab_python "$@"
