# --- 検査・実行のコンテナ：届いた tar の受け取り・検査・SQL Server と解析環境の立ち上げ・評価を、すべてこの中で行う（README.md）---
# 中で専用の Docker（dockerd）を動かす。Mac の Docker には、届いたイメージも SQL Server も読み込まない。

# --- 中の Docker の部品（静的なプログラム。公式の docker:dind から、ダイジェストで固定して写す）---
FROM docker:29.10.0-dind@sha256:4bbc7223f81db790097c6dea42fb93e05b8fead4f0431fbe6ccaba6e8473201c AS docker

# --- 土台（mounts/build-odbc-driver.sh と同じ ubuntu:24.04 のダイジェスト）---
FROM ubuntu:24.04@sha256:9c7f200c07e3d4a03e7249d2c16bf66a51120fb876aa2242cf31451412543289

# --- 道具を動かすもの：R（jsonlite）と Python は tools/lab.R・tools/lab.py、iptables は中の Docker、curl は Quarto の取得 ---
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      ca-certificates curl iptables tzdata r-base-core r-cran-jsonlite \
      python3 python3-numpy python3-threadpoolctl python3-yaml >/dev/null \
 && rm -rf /var/lib/apt/lists/* \
 && dpkg-query -W -f '${Package}=${Version}\n' r-base-core r-cran-jsonlite \
      python3 python3-numpy python3-threadpoolctl python3-yaml iptables curl \
      > /usr/local/share/lab-runner-packages.txt

COPY --from=docker /usr/local/bin/ /usr/local/bin/
COPY --from=docker /usr/local/libexec/docker/cli-plugins/ /usr/local/libexec/docker/cli-plugins/
COPY --chmod=0755 lab-runner-entrypoint.sh /usr/local/bin/lab-runner-entrypoint

# --- 道具が「検査・実行のコンテナの中」と分かる印と、文字・時刻帯の既定 ---
ENV LAB_RUNNER=1 \
    LANG=C.UTF-8 \
    TZ=Asia/Tokyo

WORKDIR /lab
# docker-init（tini）が、止めるときの合図を中の dockerd にも届ける（-g）
ENTRYPOINT ["docker-init", "-g", "--", "lab-runner-entrypoint"]
CMD ["sleep", "infinity"]
