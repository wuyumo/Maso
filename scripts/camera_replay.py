"""Run one active set per clip through the iOS camera coach, then score events locally."""
import argparse
import json
import math
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".tmp" / "camera-replay"


def match(expected, observed, tolerance):
    """Maximum one-to-one matches in time order within a symmetric window."""
    hits, missed, extra = [], [], []
    i = j = 0
    while i < len(expected) and j < len(observed):
        delta = observed[j] - expected[i]
        if delta < -tolerance:
            extra.append(observed[j])
            j += 1
        elif delta > tolerance:
            missed.append(expected[i])
            i += 1
        else:
            hits.append(round(delta, 3))
            i += 1
            j += 1
    return dict(offsets=hits, missed=missed + expected[i:], extra=extra + observed[j:])


def score(clips, directory, tolerance):
    results = {}
    tp = fp = fn = exact = 0
    for clip in clips:
        data = json.loads((directory / (clip["id"] + ".json")).read_text())
        if data["frames"] == 0 or any(t >= data["duration"] for t in clip["reps"]):
            raise ValueError(f'{clip["id"]}: empty video or label outside clip')
        observed = [e["time"] for e in data["events"] if e["kind"] == "rep"]
        comparison = match(clip["reps"], observed, tolerance)
        tp += len(comparison["offsets"])
        fp += len(comparison["extra"])
        fn += len(comparison["missed"])
        exact += len(observed) == len(clip["reps"])
        results[clip["id"]] = dict(data, movement=clip["movement"], expected=clip["reps"],
                                   observed=observed, **comparison)
        print(clip["id"], len(clip["reps"]), "expected,", len(observed), "observed")
    summary = dict(clips=len(results), exactCounts=exact, tolerance=tolerance,
                   matched=tp, extra=fp, missed=fn,
                   precision=tp / (tp + fp) if tp + fp else None,
                   recall=tp / (tp + fn) if tp + fn else None)
    report = directory / "report.json"
    report.write_text(json.dumps(dict(summary=summary, clips=results), ensure_ascii=False, indent=2))
    print(summary, report)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--videos", type=Path, help="Override the manifest directory for relative video paths")
    parser.add_argument("--tolerance", type=float, default=0.5)
    parser.add_argument("--interval", type=float, default=None, help="Sampling interval in seconds (default 0.12 legacy, 1/15 s for V2)")
    parser.add_argument("--pullup-v2", action="store_true", help="Route pull_up through the V2 counter under its independent switch")
    parser.add_argument("--trace", action="store_true", help="Write de-identified per-frame trace JSONL next to the report")
    args = parser.parse_args()
    clips = json.loads(args.manifest.read_text())
    interval = args.interval if args.interval is not None else (1.0 / 15.0 if args.pullup_v2 else 0.12)
    if not clips or not math.isfinite(args.tolerance) or args.tolerance <= 0:
        parser.error("Provide clips and a positive tolerance")
    if not math.isfinite(interval) or interval <= 0:
        parser.error("Provide a positive sampling interval")
    for clip in clips:
        if args.pullup_v2 and not clip.get("exercise_id"):
            parser.error(f"V2 replay needs a stable exercise_id: {clip.get('id')}")
    seen = {"input", "report"}
    clips_out = []
    for clip in clips:
        name = clip["id"]
        video = (args.videos or args.manifest.parent).joinpath(clip["file"]).resolve()
        reps = clip["reps"]
        if not re.fullmatch("[a-z0-9_-]+", name) or name in seen or not video.is_file():
            parser.error(f"Invalid or duplicate ID, or missing video: {name}")
        if not isinstance(reps, list) or any(type(t) not in (int, float) or not math.isfinite(t)
                or t < 0 for t in reps) or reps != sorted(set(reps)):
            parser.error(f"Expected increasing completion times in seconds: {name}")
        seen.add(name)
        item = dict(clip)
        item["file"] = str(video)
        if clip.get("exercise_id") is not None:
            item["exerciseId"] = clip["exercise_id"]
        clips_out.append(item)
    WORK.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=WORK))
    (directory / "input.json").write_text(json.dumps({
        "clips": clips_out, "interval": interval,
        "v2Enabled": bool(args.pullup_v2), "trace": bool(args.trace)
    }))
    # Compile the actual app declarations without importing the iOS-only UI on macOS.
    logic = (ROOT / "Maso/Coaching/CameraCoachingLogic.swift").read_text()
    camera = (ROOT / "Maso/Coaching/CoachingCameraStage.swift").read_text()
    sections = [
        ("enum CoachingMovement:", "enum CameraCoachingAuthorization:"),
        ("enum CoachingRepAnnouncer {", "struct CoachingInstalledVoice:"),
        ("struct CoachingVoiceCoach:", "enum CoachingExportOrientation {"),
        ("enum CoachingJoint:", "enum CoachingPoseProjector {"),
        ("enum CoachingRestSignal:", "struct CoachingPace:"),
        ("struct CoachingAutoCompletePolicy:", "enum CoachingTimelapseExporter {"),
    ]
    source = "".join(logic[logic.index(start):logic.index(end)] for start, end in sections)
    start = camera.index("static func joints(from")
    source += camera[start:camera.index("\n}", start)].removeprefix("static ") + "\n"
    source += (ROOT / "scripts/camera_replay.swift").read_text()
    try:
        subprocess.run([sys.executable, "scripts/low_memory_build.py", "run", "--",
                        "xcrun", "swift", "-", str(directory)], input=source, text=True,
                       cwd=ROOT, check=True)
        score(clips, directory, args.tolerance)
    finally:
        print("Replay evidence:", directory)


if __name__ == "__main__":
    main()
