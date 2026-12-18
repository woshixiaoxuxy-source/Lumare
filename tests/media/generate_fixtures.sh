#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/build/media-fixtures}"

FFMPEG_BIN="${FFMPEG_BIN:-$(command -v ffmpeg || true)}"
if [[ -z "$FFMPEG_BIN" && -x "$HOME/.local/bin/ffmpeg" ]]; then
  FFMPEG_BIN="$HOME/.local/bin/ffmpeg"
fi

if [[ -z "$FFMPEG_BIN" ]]; then
  echo "错误：未找到 ffmpeg，请确保 ffmpeg 在 PATH 或 ~/.local/bin/ffmpeg 中。" >&2
  exit 1
fi

mkdir -p "$OUT_DIR"

echo "使用 ffmpeg: $FFMPEG_BIN"
echo "输出目录: $OUT_DIR"

# 1. 有声连续正弦波样例 (2s, H.264 640x360@30fps + AAC 48kHz stereo, 440Hz @ ~-12 dBFS peak / -15 dBFS RMS)
"$FFMPEG_BIN" -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc2=size=640x360:rate=30:duration=2" \
  -f lavfi -i "aevalsrc=exprs='0.25*sin(2*PI*440*t)|0.25*sin(2*PI*440*t)':s=48000:d=2:c=stereo" \
  -map 0:v:0 -map 1:a:0 \
  -c:v libx264 -pix_fmt yuv420p -preset ultrafast -crf 23 \
  -c:a aac -b:a 128k -ar 48000 -ac 2 \
  -movflags +faststart \
  "$OUT_DIR/audible_sine.mp4"

# 2. 有声周期脉冲节拍样例 (2s, 模拟离线音画同步测试页：每 1.0s 发出 160ms 440Hz/880Hz 脉冲)
"$FFMPEG_BIN" -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc2=size=640x360:rate=30:duration=2" \
  -f lavfi -i "aevalsrc=exprs='0.22*sin(2*PI*(if(lt(t,1),880,440))*t)*lt(mod(t,1),0.16)|0.22*sin(2*PI*(if(lt(t,1),880,440))*t)*lt(mod(t,1),0.16)':s=48000:d=2:c=stereo" \
  -map 0:v:0 -map 1:a:0 \
  -c:v libx264 -pix_fmt yuv420p -preset ultrafast -crf 23 \
  -c:a aac -b:a 128k -ar 48000 -ac 2 \
  -movflags +faststart \
  "$OUT_DIR/audible_beeps.mp4"

# 3. 静音音轨样例 (2s, 含 48kHz stereo AAC 音轨但样本全为静音)
"$FFMPEG_BIN" -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc2=size=640x360:rate=30:duration=2" \
  -f lavfi -i "anullsrc=channel_layout=stereo:sample_rate=48000" \
  -t 2 \
  -map 0:v:0 -map 1:a:0 \
  -c:v libx264 -pix_fmt yuv420p -preset ultrafast -crf 23 \
  -c:a aac -b:a 128k -ar 48000 -ac 2 \
  -movflags +faststart \
  "$OUT_DIR/silent_track.mp4"

# 4. 无音轨样例 (2s, 仅含 H.264 视频轨)
"$FFMPEG_BIN" -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc2=size=640x360:rate=30:duration=2" \
  -an \
  -c:v libx264 -pix_fmt yuv420p -preset ultrafast -crf 23 \
  -movflags +faststart \
  "$OUT_DIR/no_audio_track.mp4"

# 5. 极低音量边界样例 (2s, ~-65 dBFS peak / -68 dBFS RMS 极微弱信号，低于默认静音阈值 -45/-50 dBFS)
"$FFMPEG_BIN" -y -hide_banner -loglevel error \
  -f lavfi -i "testsrc2=size=640x360:rate=30:duration=2" \
  -f lavfi -i "aevalsrc=exprs='0.00056*sin(2*PI*440*t)|0.00056*sin(2*PI*440*t)':s=48000:d=2:c=stereo" \
  -map 0:v:0 -map 1:a:0 \
  -c:v libx264 -pix_fmt yuv420p -preset ultrafast -crf 23 \
  -c:a aac -b:a 128k -ar 48000 -ac 2 \
  -movflags +faststart \
  "$OUT_DIR/very_quiet_noise.mp4"

# 6. 纯音频无视频轨样例 (2s, 用于验证缺失视频轨的失败退出码 4)
"$FFMPEG_BIN" -y -hide_banner -loglevel error \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=2" \
  -filter_complex "[0:a]volume=0.25,aformat=channel_layouts=stereo[aout]" \
  -vn -map "[aout]" \
  -c:a aac -b:a 128k -ar 48000 -ac 2 \
  -movflags +faststart \
  "$OUT_DIR/audio_only.mp4"

# 7. 空文件边界样例 (0 字节，用于验证不可读容器的失败退出码 2)
: > "$OUT_DIR/corrupt_empty.mp4"

echo "已生成全部测试样例："
ls -lh "$OUT_DIR"/*.mp4
