#!/usr/bin/env python3
"""Files a "wrong" VVin feedback for a dictation that came out misheard, the same way the Feedback popover does.

Meant for Claude in any conversation: when a message of his reads like a dictation that went wrong and the
intended words are clear, run

    python3 ~/Documents/Claude/VVin/Tools/report-misheard.py "text as it arrived" "what he meant"

The dictation is found in VVin's history by its text, so its recording goes into the feedback as well.
"""
import datetime
import difflib
import json
import os
import re
import shutil
import sys

SUPPORT = os.path.expanduser("~/Library/Application Support/VVin")
HISTORY = os.path.join(SUPPORT, "History", "transcripts.jsonl")
RECORDINGS = os.path.join(SUPPORT, "History", "Recordings")
FEEDBACK = os.path.join(SUPPORT, "Feedback")


def words(text):
    return re.findall(r"\w+", text.lower())


def match(heard, text):
    """How well the arrived text fits a history entry; a quoted part of a long dictation still fits fully."""
    h, t = words(heard), words(text)
    if not h or not t:
        return 0.0
    joined = " ".join(h)
    if joined in " ".join(t):
        return 1.0
    window = len(h)
    best = 0.0
    for start in range(0, max(1, len(t) - window + 1)):
        best = max(best, difflib.SequenceMatcher(None, h, t[start:start + window]).ratio())
    return best


def main():
    if len(sys.argv) != 3 or not sys.argv[1].strip() or not sys.argv[2].strip():
        sys.exit(__doc__)
    heard, meant = sys.argv[1].strip(), sys.argv[2].strip()

    since = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=7)
    entries = []
    with open(HISTORY, encoding="utf-8") as log:
        for line in log:
            entry = json.loads(line)
            if datetime.datetime.fromisoformat(entry["date"].replace("Z", "+00:00")) >= since:
                entries.append(entry)
    # Newest first, so of equally good matches the latest dictation wins.
    scored = sorted(((match(heard, e["text"]), e["date"], e) for e in entries), key=lambda s: (s[0], s[1]), reverse=True)
    if not scored or scored[0][0] < 0.6:
        sys.exit("No dictation from the last 7 days matches that text, so nothing was reported.")
    entry = scored[0][2]

    for name in os.listdir(FEEDBACK):
        path = os.path.join(FEEDBACK, name, "feedback.json")
        if os.path.exists(path):
            with open(path, encoding="utf-8") as existing:
                saved = json.load(existing)
            if saved.get("last_dictation", {}).get("recorded_at") == entry["date"] and meant in saved.get("note", ""):
                sys.exit(f"Already reported in {os.path.join(FEEDBACK, name)}")

    now = datetime.datetime.now()
    folder = os.path.join(FEEDBACK, now.strftime("%Y-%m-%d %H-%M-%S") + " wrong")
    os.makedirs(folder)
    feedback = {
        "kind": "wrong",
        "saved_at": now.astimezone().isoformat(),
        "note": f"Meant: {meant} (reported by Claude from a conversation)",
        "last_dictation": {
            "recorded_at": entry["date"],
            "pasted_text": entry["text"],
            "raw_text": entry.get("raw"),
            "language": entry.get("language"),
            "audio_seconds": entry.get("audio_seconds"),
            "transcription_seconds": entry.get("transcription_seconds"),
            "target_app": entry.get("app"),
            "microphone": entry.get("microphone"),
            "confidence": entry.get("confidence"),
            "unsure_words": entry.get("unsure_words"),
            "background_db": entry.get("background_db"),
            "speech_db": entry.get("speech_db"),
        },
    }
    # The recording goes in first, so a folder never holds a report without the audio it is about.
    recording = entry.get("recording") and os.path.join(RECORDINGS, entry["recording"])
    has_audio = bool(recording) and os.path.exists(recording)
    if has_audio:
        shutil.copy2(recording, os.path.join(folder, "audio.m4a"))
    with open(os.path.join(folder, "feedback.json"), "w", encoding="utf-8") as out:
        json.dump(feedback, out, ensure_ascii=False, indent=2)
    print(f"Reported {'with its recording' if has_audio else 'without a recording (it is over 30 days old)'} in {folder}")

main()
