#!/usr/bin/env bash
set -euo pipefail

# Assemble YouTube-ready 1080x1920 vertical MP4s for RAJU SAHIB – PACHA LOKAH (Arabic Adaptation)
# Strips Flow scratch audio, normalizes resolution to 1080x1920 @ 30fps,
# optionally mixes Arabic voiceover + BGM/SFX if present, and muxes RTL Arabic .srt subtitles.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLIPS_DIR="$ROOT_DIR/11_GENERATED_VIDEO_CLIPS"
VO_DIR="$ROOT_DIR/12_ARABIC_VOICEOVERS"
BGM_DIR="$ROOT_DIR/13_MUSIC_AND_SOUND_EFFECTS"
SUB_DIR="$ROOT_DIR/14_SUBTITLES"
OUT_DIR="$ROOT_DIR/15_FINAL_EPISODES"
TMP_DIR="$OUT_DIR/.tmp_build"

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "ERROR: ffmpeg is not installed. Install it first (e.g. brew install ffmpeg)."
  exit 1
fi

mkdir -p "$OUT_DIR" "$TMP_DIR"

assemble_episode() {
  local ep_name="$1"        # e.g. TEASER, PART_01, PART_02, PART_03
  local out_file="$2"       # e.g. RAJU_SAHIB_ARABIC_TEASER_1080x1920.mp4
  local ep_clips_dir="$CLIPS_DIR/$ep_name"
  local srt_file="$SUB_DIR/${ep_name}.srt"
  local vo_file="$VO_DIR/${ep_name}/${ep_name}_VO.wav"
  local bgm_file="$BGM_DIR/${ep_name}_BGM.wav"

  if [ ! -d "$ep_clips_dir" ]; then
    echo "SKIP: $ep_clips_dir not found."
    return 0
  fi

  local concat_list="$TMP_DIR/${ep_name}_concat.txt"
  : > "$concat_list"

  local idx=0
  for clip in $(ls -1 "$ep_clips_dir"/*.mp4 2>/dev/null | sort); do
    local norm_clip="$TMP_DIR/${ep_name}_$(printf '%02d' "$idx").mp4"
    # Strip scratch audio (-an) and normalize to 1080x1920 30fps H.264
    ffmpeg -y -i "$clip" -an \
      -vf "scale=1080:1920:force_original_aspect_ratio=increase,crop=1080:1920,fps=30,format=yuv420p" \
      -c:v libx264 -preset medium -crf 18 -movflags +faststart \
      "$norm_clip" >/dev/null 2>&1
    echo "file '$norm_clip'" >> "$concat_list"
    idx=$((idx + 1))
  done

  if [ "$idx" -eq 0 ]; then
    echo "SKIP: No MP4 clips in $ep_clips_dir."
    return 0
  fi

  local video_only="$TMP_DIR/${ep_name}_video_only.mp4"
  ffmpeg -y -f concat -safe 0 -i "$concat_list" -c copy "$video_only" >/dev/null 2>&1

  local final_out="$OUT_DIR/$out_file"

  if [ -f "$vo_file" ] && [ -f "$bgm_file" ] && [ -f "$srt_file" ]; then
    ffmpeg -y -i "$video_only" -i "$vo_file" -i "$bgm_file" -i "$srt_file" \
      -filter_complex "[1:a]volume=1.0[vo];[2:a]volume=0.28[bgm];[vo][bgm]amix=inputs=2:duration=first:dropout_transition=2[aout]" \
      -map 0:v -map "[aout]" -map 3:s \
      -c:v copy -c:a aac -b:a 192k -c:s mov_text -metadata:s:s:0 language=ara \
      -movflags +faststart "$final_out" >/dev/null 2>&1
  elif [ -f "$srt_file" ]; then
    ffmpeg -y -i "$video_only" -i "$srt_file" \
      -map 0:v -map 1:s -c:v copy -c:s mov_text -metadata:s:s:0 language=ara \
      -movflags +faststart "$final_out" >/dev/null 2>&1
  else
    cp "$video_only" "$final_out"
  fi

  echo "BUILT: $final_out ($idx clips)"
}

assemble_episode "TEASER" "RAJU_SAHIB_ARABIC_TEASER_1080x1920.mp4"
assemble_episode "PART_01" "RAJU_SAHIB_ARABIC_PART_01_1080x1920.mp4"
assemble_episode "PART_02" "RAJU_SAHIB_ARABIC_PART_02_1080x1920.mp4"
assemble_episode "PART_03" "RAJU_SAHIB_ARABIC_PART_03_1080x1920.mp4"

rm -rf "$TMP_DIR"
echo "Done."
