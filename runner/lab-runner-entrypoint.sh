#!/bin/sh
# --- 検査・実行のコンテナの入口：中の Docker（dockerd）を起こし、使えるまで待ってから、渡された命令を走らせる（README.md）---
set -eu

# --- iptables：nft で動かなければ legacy に切り替える（公式の dockerd-entrypoint.sh と同じ考え）---
if ! iptables -nL >/dev/null 2>&1; then
  update-alternatives --set iptables /usr/sbin/iptables-legacy >/dev/null
  update-alternatives --set ip6tables /usr/sbin/ip6tables-legacy >/dev/null
fi

# --- dind：cgroup v2 の入れ子などを整えてから dockerd を起こす（記録は /var/log/dockerd.log）---
dind dockerd --host=unix:///var/run/docker.sock >/var/log/dockerd.log 2>&1 &

waited=0
until docker info >/dev/null 2>&1; do
  waited=$((waited + 1))
  if [ "$waited" -ge 90 ]; then
    echo "中の Docker が起きませんでした（/var/log/dockerd.log の最後）:" >&2
    tail -n 20 /var/log/dockerd.log >&2
    exit 1
  fi
  sleep 1
done
exec "$@"
