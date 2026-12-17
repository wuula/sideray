#!/bin/bash
# Regenerate the README demo GIFs and screenshots (English + Chinese) into docs/media/.
#
# SideRay covers the screen with a Mac desktop drawn in code (menu bar, Dock, pointer, working Terminal /
# Mail / browser / Finder windows — Sources/SideRay/App/DemoDesktop.swift) and plays four scripted moments
# on it through her real UI. Lines and data live in DemoRecorder.swift and scripts/demo/<lang>.json.
#
# Privacy: it captures ONLY SideRay's own windows (ScreenCaptureKit filter), using a throwaway SIDERAY_HOME
# with scripted content — nothing from your real screen, config, chat history or keys can end up in the
# images. No model is called.
#
# Needs ffmpeg (brew install ffmpeg) and Screen Recording permission for the terminal you run this from.
# The main screen (or SIDERAY_DEMO_SCREEN=<index>) is covered for ~1.5 min per language; don't type meanwhile.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v ffmpeg >/dev/null || { echo "needs ffmpeg: brew install ffmpeg" >&2; exit 1; }

swift build -c release >/dev/null
BIN="$(swift build -c release --show-bin-path)/SideRay"
MEDIA=docs/media
mkdir -p "$MEDIA"

WORK=$(mktemp -d /tmp/sideray-demo.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

for lang in ${@:-en zh}; do
  HOME_DIR="$WORK/home-$lang"; OUT="$WORK/out-$lang"
  mkdir -p "$HOME_DIR" "$OUT"
  # Quiet, model-free config: no proactive watcher, no morning question, no debrief, no speech.
  cat > "$HOME_DIR/config.json" <<JSON
{
  "ui": { "language": "$lang", "speakRemarks": false, "speakTypedReplies": false, "showAvatar": true },
  "watcher": { "enabled": false, "dailyGoalPrompt": false, "debriefTime": null }
}
JSON
  # Scripted chat history for the chat-window screenshot.
  python3 - "scripts/demo/$lang.json" "$HOME_DIR/chat.jsonl" <<'PY'
import json, sys, uuid, datetime
script, out = sys.argv[1], sys.argv[2]
# Fixed clock (today, the times in the script — they match the GIF's menu bar), so the screenshot doesn't
# reveal when you ran this.
today = datetime.datetime.now().astimezone()
with open(out, "w") as f:
    for m in json.load(open(script)).get("chat", []):
        h, mi = map(int, m["time"].split(":"))
        ts = today.replace(hour=h, minute=mi, second=0, microsecond=0).astimezone(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
        f.write(json.dumps({"id": str(uuid.uuid4()), "ts": ts, "from": m["from"], "kind": "text",
                            "source": m["source"], "text": m["text"]}, ensure_ascii=False) + "\n")
PY
  echo "▶︎ recording $lang …"
  SIDERAY_HOME="$HOME_DIR" SIDERAY_LANG="$lang" SIDERAY_SELFTEST_DEMO="scripts/demo/$lang.json" \
    SIDERAY_SELFTEST_OUT="$OUT" "$BIN"
  # One palette for the whole GIF, only changed rectangles re-encoded → small file.
  # Two GIFs: the assistant (demo-<lang>.gif) and the friend (demo-friend-<lang>.gif).
  for part in work friend; do
    name="demo-$lang.gif"; [[ $part == friend ]] && name="demo-friend-$lang.gif"
    ffmpeg -loglevel error -y -f concat -i "$OUT/frames-$part/list.txt" \
      -vf "split[a][b];[a]palettegen=max_colors=256:stats_mode=full[p];[b][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle" \
      -fps_mode vfr -loop 0 "$MEDIA/$name"
  done
  for f in chat settings confirm; do
    [[ -f "$OUT/$f.png" ]] && cp "$OUT/$f.png" "$MEDIA/$f-$lang.png"
  done
done
ls -lh "$MEDIA"
