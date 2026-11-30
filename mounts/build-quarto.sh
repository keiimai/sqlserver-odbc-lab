#!/bin/bash
# --- 公式の配布物から実行時に差し込む Quarto 一式を作る（README.md「差し込むもの」）---
set -euo pipefail
platform="${1:?プラットフォーム（linux/amd64 か linux/arm64）を渡してください}"
dest="${2:?出力先を渡してください}"

# --- Quarto の版と、プラットフォームごとの配布物の SHA-256 を選ぶ（README.md「差し込むもの」）---
version="1.9.36"
case "$platform" in
  linux/amd64) arch=amd64; sha=39d2e4546274be39a27cceeeed21a60b693c4c477a8c8cb43fb34326442f3910 ;;
  linux/arm64) arch=arm64; sha=6f4b2fee6be469ae038a23fe3196010f29d7716129eed2891524c1f88ad82f2f ;;
  *) echo "対応していないプラットフォームです: $platform" >&2; exit 1 ;;
esac
url="https://github.com/quarto-dev/quarto-cli/releases/download/v${version}/quarto-${version}-linux-${arch}.tar.gz"

# --- 書き終えてから置き換える（半端な一式を残さない）---
mkdir -p "$(dirname "$dest")"
dest="$(cd "$(dirname "$dest")" && pwd)/$(basename "$dest")"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$root/_tmp"
work="$(mktemp -d "$root/_tmp/quarto.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
partial="$work/bundle"
archive="$work/quarto.tar.gz"
mkdir "$partial"
curl -fsSL -o "$archive" "$url"
echo "$sha  $archive" | sha256sum -c - >/dev/null
tar -xzf "$archive" -C "$partial" --strip-components=1
if [ ! -x "$partial/bin/quarto" ]; then
  echo "公式の tar に bin/quarto がありません: $url" >&2
  exit 1
fi

# --- 一式の検査結果と出どころを記録する（README.md「差し込むもの」）---
printf '\xef\xbb\xbf"check","status","detail"\n"tar_sha256","PASS","%s"\n"files","PASS","bin/quarto"\n' \
  "$sha" > "$partial/build-checks.csv"
printf '{"name":"Quarto","version":"%s","platform":"%s","sha256":"%s","url":"%s","source":"lab"}\n' \
  "$version" "$platform" "$sha" "$url" > "$partial/quarto.json"
rm -rf "$dest"
mv "$partial" "$dest"
echo "[mounts] 作りました: $dest"
