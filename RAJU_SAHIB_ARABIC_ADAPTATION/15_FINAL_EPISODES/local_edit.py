#!/usr/bin/env python3
"""
Python Local Video Editor & Exporter for RAJU SAHIB – PACHA LOKAH (Arabic Adaptation).

Parses RTL Arabic .srt subtitles and 11_GENERATED_VIDEO_CLIPS/, generates an
edit_plan.json manifest, and invokes the native macOS AVFoundation exporter
(export_episodes.swift) to strip Flow scratch audio, scale/crop to 1080x1920,
burn in RTL Arabic captions, and export final MP4s without requiring ffmpeg or moviepy.
"""

import argparse
import json
import re
import subprocess
from pathlib import Path
from typing import Dict, List


ROOT_DIR = Path(__file__).resolve().parent.parent
CLIPS_DIR = ROOT_DIR / "11_GENERATED_VIDEO_CLIPS"
SUBS_DIR = ROOT_DIR / "14_SUBTITLES"
OUT_DIR = ROOT_DIR / "15_FINAL_EPISODES"
SWIFT_SRC = OUT_DIR / "export_episodes.swift"
SWIFT_BIN = Path("/tmp/export_episodes")

EPISODES = ["TEASER", "PART_01", "PART_02", "PART_03"]


def parse_srt(srt_path: Path) -> List[Dict[str, str]]:
    """Parse an SRT file into a list of cue dictionaries."""
    if not srt_path.exists():
        return []
    raw = srt_path.read_text(encoding="utf-8").replace("\r\n", "\n")
    cues: List[Dict[str, str]] = []
    for block in raw.strip().split("\n\n"):
        lines = [line.strip() for line in block.split("\n") if line.strip()]
        if len(lines) < 3:
            continue
        match = re.match(r"(.+?)\s*-->\s*(.+)", lines[1])
        if not match:
            continue
        cues.append(
            {
                "index": lines[0],
                "start": match.group(1),
                "end": match.group(2),
                "text": "\n".join(lines[2:]),
            }
        )
    return cues


def build_edit_plan() -> Dict[str, object]:
    """Build a JSON edit plan summarizing clips and RTL Arabic cues per episode."""
    plan: Dict[str, object] = {
        "project": "RAJU_SAHIB_ARABIC",
        "resolution": "1080x1920",
        "fps": 30,
        "scratch_audio": "stripped",
        "episodes": {},
    }
    for ep in EPISODES:
        ep_clips = sorted((CLIPS_DIR / ep).glob("*.mp4"))
        cues = parse_srt(SUBS_DIR / f"{ep}.srt")
        plan["episodes"][ep] = {
            "clip_count": len(ep_clips),
            "clips": [str(p.relative_to(ROOT_DIR)) for p in ep_clips],
            "subtitle_count": len(cues),
            "subtitles": cues,
            "output": str((OUT_DIR / f"RAJU_SAHIB_ARABIC_{ep}_1080x1920.mp4").relative_to(ROOT_DIR)),
        }
    return plan


def ensure_exporter_binary() -> None:
    """Compile export_episodes.swift if needed."""
    if not SWIFT_BIN.exists() or SWIFT_SRC.stat().st_mtime > SWIFT_BIN.stat().st_mtime:
        subprocess.run(
            ["swiftc", "-parse-as-library", str(SWIFT_SRC), "-o", str(SWIFT_BIN)],
            check=True,
        )


def main() -> None:
    parser = argparse.ArgumentParser(description="Local Python video editor & exporter")
    parser.add_argument(
        "--plan-only",
        action="store_true",
        help="Write edit_plan.json without re-rendering MP4s",
    )
    args = parser.parse_args()

    plan = build_edit_plan()
    plan_path = OUT_DIR / "edit_plan.json"
    plan_path.write_text(json.dumps(plan, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"Wrote edit plan: {plan_path}")

    for ep, info in plan["episodes"].items():  # type: ignore[union-attr]
        print(f"  - {ep}: {info['clip_count']} clips, {info['subtitle_count']} RTL Arabic cues -> {info['output']}")

    if args.plan_only:
        return

    ensure_exporter_binary()
    subprocess.run([str(SWIFT_BIN)], check=True)


if __name__ == "__main__":
    main()
