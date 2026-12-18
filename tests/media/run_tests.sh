#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
FIXTURE_DIR="$ROOT_DIR/build/media-fixtures"
BIN_PATH="$FIXTURE_DIR/verify_media"
SRC_PATH="$ROOT_DIR/tests/media/verify_media.swift"

ARCH="$(uname -m)"
TARGET_TRIPLE="${ARCH}-apple-macosx15.0"

REGEN=0
for arg in "$@"; do
  case "$arg" in
    --regen) REGEN=1 ;;
  esac
done

mkdir -p "$FIXTURE_DIR"

echo "==> 编译 verify_media ($TARGET_TRIPLE)"
swiftc -O -target "$TARGET_TRIPLE" "$SRC_PATH" -o "$BIN_PATH"

if [[ "$REGEN" -eq 1 || ! -f "$FIXTURE_DIR/audible_sine.mp4" || ! -f "$FIXTURE_DIR/silent_track.mp4" || ! -f "$FIXTURE_DIR/no_audio_track.mp4" ]]; then
  echo "==> 生成 ffmpeg 合成测试样例"
  bash "$ROOT_DIR/tests/media/generate_fixtures.sh" "$FIXTURE_DIR"
fi

TOTAL=0
PASSED=0
FAILED=0

run_case() {
  local name="$1"
  local expected_exit="$2"
  shift 2

  TOTAL=$((TOTAL + 1))
  set +e
  local output
  output="$("$BIN_PATH" "$@" 2>&1)"
  local actual_exit=$?
  set -e

  if [[ "$actual_exit" -eq "$expected_exit" ]]; then
    PASSED=$((PASSED + 1))
    printf "[OK]   #%-2d %-42s (exit=%d)\n" "$TOTAL" "$name" "$actual_exit"
  else
    FAILED=$((FAILED + 1))
    printf "[FAIL] #%-2d %-42s (expected=%d, actual=%d)\n" "$TOTAL" "$name" "$expected_exit" "$actual_exit"
    echo "$output" | sed 's/^/       /'
  fi
}

echo "==> 执行媒体验证测试矩阵"

run_case "有声正弦波 -> audio 模式通过" 0 \
  "$FIXTURE_DIR/audible_sine.mp4" audio

run_case "有声正弦波 -> silent 模式拒绝" 6 \
  "$FIXTURE_DIR/audible_sine.mp4" silent

run_case "周期脉冲节拍 -> audio 模式通过" 0 \
  "$FIXTURE_DIR/audible_beeps.mp4" audio

run_case "周期脉冲节拍 -> silent 模式拒绝" 6 \
  "$FIXTURE_DIR/audible_beeps.mp4" silent

run_case "静音音轨 -> silent 模式通过" 0 \
  "$FIXTURE_DIR/silent_track.mp4" silent

run_case "静音音轨 -> silent+require-audio-track通过" 0 \
  "$FIXTURE_DIR/silent_track.mp4" silent --require-audio-track

run_case "静音音轨 -> audio 模式拒绝" 6 \
  "$FIXTURE_DIR/silent_track.mp4" audio

run_case "无音轨 -> silent 模式通过" 0 \
  "$FIXTURE_DIR/no_audio_track.mp4" silent

run_case "无音轨 -> silent+require-audio-track拒绝" 5 \
  "$FIXTURE_DIR/no_audio_track.mp4" silent --require-audio-track

run_case "无音轨 -> audio 模式拒绝" 5 \
  "$FIXTURE_DIR/no_audio_track.mp4" audio

run_case "极低底噪(-65dBFS) -> audio 默认阈值拒绝" 6 \
  "$FIXTURE_DIR/very_quiet_noise.mp4" audio

run_case "极低底噪(-65dBFS) -> silent 默认阈值通过" 0 \
  "$FIXTURE_DIR/very_quiet_noise.mp4" silent

run_case "极低底噪(-65dBFS) -> 自定义阈值(-70/-72)通过" 0 \
  "$FIXTURE_DIR/very_quiet_noise.mp4" audio --peak-threshold-dbfs -70 --rms-threshold-dbfs -72

run_case "纯音频无视频轨 -> audio 模式拒绝" 4 \
  "$FIXTURE_DIR/audio_only.mp4" audio

run_case "纯音频无视频轨 -> silent 模式拒绝" 4 \
  "$FIXTURE_DIR/audio_only.mp4" silent

run_case "空文件(0B) -> 容器不可读拒绝" 2 \
  "$FIXTURE_DIR/corrupt_empty.mp4" audio

run_case "不存在文件 -> 容器不可读拒绝" 2 \
  "$FIXTURE_DIR/not_found_case.mp4" audio

run_case "时长低于 min-duration(5s) -> 时长失败" 3 \
  "$FIXTURE_DIR/audible_sine.mp4" audio --min-duration 5.0

run_case "非法模式参数 -> 参数错误" 1 \
  "$FIXTURE_DIR/audible_sine.mp4" invalid_mode

# JSON 输出格式校验
TOTAL=$((TOTAL + 1))
set +e
JSON_OUT="$("$BIN_PATH" "$FIXTURE_DIR/audible_sine.mp4" audio --json 2>&1)"
JSON_EXIT=$?
set -e
if [[ "$JSON_EXIT" -eq 0 ]] && echo "$JSON_OUT" | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["passed"] is True and d["audio"]["isNonSilent"] is True and d["video"]["decodable"] is True' 2>/dev/null; then
  PASSED=$((PASSED + 1))
  printf "[OK]   #%-2d %-42s (exit=%d)\n" "$TOTAL" "JSON 报告结构化输出校验" "$JSON_EXIT"
else
  FAILED=$((FAILED + 1))
  printf "[FAIL] #%-2d %-42s (exit=%d)\n" "$TOTAL" "JSON 报告结构化输出校验" "$JSON_EXIT"
  echo "$JSON_OUT" | sed 's/^/       /'
fi

echo ""
echo "==> 测试汇总: $PASSED/$TOTAL 通过, $FAILED 失败"
if [[ "$FAILED" -ne 0 ]]; then
  exit 1
fi
