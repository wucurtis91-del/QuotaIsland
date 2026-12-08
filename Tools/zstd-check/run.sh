#!/bin/sh
set -eu

# 测 Sources/IslandPals/App/ZstdDecoder.swift 用的解压器（两份要保持一样）。
# 样本不在仓库里：每个 名字.zst 配一个 名字.ref（官方 zstd 解出来的正确结果），放进 build/zstdfix/ 或作为参数传目录。
# 例：zstd -19 some.txt -o build/zstdfix/x.zst && cp some.txt build/zstdfix/x.ref
FIXTURE_DIR="${1:-build/zstdfix}"
TMP_BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/zstd-check.XXXXXX")"
trap 'rm -rf "$TMP_BUILD_DIR"' EXIT

swiftc -O -swift-version 5 -o "$TMP_BUILD_DIR/zstd-check" \
    Tools/zstd-check/main.swift \
    Tools/zstd-check/ZstdDecoder.swift

"$TMP_BUILD_DIR/zstd-check" "$FIXTURE_DIR"
