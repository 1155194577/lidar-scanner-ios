#!/usr/bin/env python3
"""ScanMemory prototype: one long-context request over a whole LiDAR scan.

Reads a LiDAR Scanner formatVersion-2 metadata.jsonl, strips GPS and
absolute timestamps, builds (a) a deterministic ground-truth summary used
to verify the model, and (b) a single prompt containing the full stripped
metadata plus a compact per-frame digest. Optionally calls SubQ Savant
through its OpenAI-compatible API when SUBQ_API_KEY is set in the
environment. The prompt itself is never written to disk by default,
because poses/feature points are the user's private scan data.
"""
import argparse
import collections
import json
import math
import os
import sys
import urllib.request

PRIVATE_KEYS = {"gps", "unixTime", "timestamp", "exposureMidTimestamp"}
MODEL = "subq-savant-1.4"
ENDPOINT = "https://api.subq.ai/v1/chat/completions"

QUESTIONS = [
    "How many frames are in the scan, over how many seconds, and did tracking ever leave the 'normal' state? Cite frame indices.",
    "Which plane classifications appear, in which frame does each first appear, and which persist to the final frame?",
    "Describe the camera trajectory: start/end position, total path length, and the bounding box, in metres.",
    "Were exposure and white balance actually locked for the whole scan? Give the observed ISO and exposure-duration ranges and any frame that breaks the lock.",
    "How many unique feature-point IDs were tracked across the whole scan, and in which frame is the feature-point count highest?",
    "Write a short accessibility-oriented scene summary a blind user could act on, and explicitly mark anything the metadata cannot support (do not invent objects).",
]


def load(path):
    rows = []
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def strip(row):
    return {k: v for k, v in row.items() if k not in PRIVATE_KEYS}


def translation(row):
    pose = row.get("pose") or []
    if len(pose) == 16:
        return pose[12], pose[13], pose[14]
    return None


def ground_truth(rows):
    tracking = collections.Counter(r.get("trackingState") for r in rows)
    mapping = collections.Counter(r.get("worldMapping") for r in rows)
    planes = {}
    for i, r in enumerate(rows):
        for p in r.get("planes") or []:
            c = p.get("classification", "unknown")
            rec = planes.setdefault(c, {"first_frame": i, "last_frame": i,
                                        "frames_present": 0, "plane_instances": 0,
                                        "_last_counted": -1})
            rec["last_frame"] = i
            rec["plane_instances"] += 1
            if rec["_last_counted"] != i:
                rec["frames_present"] += 1
                rec["_last_counted"] = i
    pts = [translation(r) for r in rows]
    pts = [p for p in pts if p]
    path = sum(math.dist(a, b) for a, b in zip(pts, pts[1:]))
    bbox = None
    if pts:
        bbox = {
            "min": [round(min(p[i] for p in pts), 3) for i in range(3)],
            "max": [round(max(p[i] for p in pts), 3) for i in range(3)],
        }
    isos = [r["iso"] for r in rows if isinstance(r.get("iso"), (int, float))]
    exps = [r["exposureDurationSeconds"] for r in rows
            if isinstance(r.get("exposureDurationSeconds"), (int, float))]
    feat_ids = set()
    feat_counts = []
    for r in rows:
        fp = r.get("featurePoints") or {}
        ids = fp.get("ids") or []
        feat_ids.update(ids)
        feat_counts.append(len(ids))
    for rec in planes.values():
        rec.pop("_last_counted", None)
    elapsed = [r["elapsedSeconds"] for r in rows
               if isinstance(r.get("elapsedSeconds"), (int, float))]
    return {
        "frames": len(rows),
        "duration_seconds": (max(elapsed) - min(elapsed)) if elapsed else None,
        "tracking_states": dict(tracking),
        "world_mapping_states": dict(mapping),
        "plane_classifications": planes,
        "trajectory": {
            "start_m": [round(v, 3) for v in pts[0]] if pts else None,
            "end_m": [round(v, 3) for v in pts[-1]] if pts else None,
            "path_length_m": round(path, 3),
            "bbox_m": bbox,
        },
        "exposure": {
            "locked_frames": sum(1 for r in rows if r.get("exposureLocked")),
            "iso_min": round(min(isos), 1) if isos else None,
            "iso_max": round(max(isos), 1) if isos else None,
            "duration_s_min": min(exps) if exps else None,
            "duration_s_max": max(exps) if exps else None,
        },
        "feature_points": {
            "unique_ids": len(feat_ids),
            "max_in_one_frame": max(feat_counts) if feat_counts else 0,
            "max_frame": feat_counts.index(max(feat_counts)) if feat_counts else None,
        },
        "mesh_anchor_count_max": max((r.get("meshAnchorCount") or 0) for r in rows),
        "pose_segments": sorted({r.get("poseSegment") for r in rows}),
    }


def digest_line(i, r):
    t = translation(r)
    planes = collections.Counter(p.get("classification", "?") for p in r.get("planes") or [])
    return (
        f"f{i} t={r.get('elapsedSeconds')} pos="
        + (",".join(f"{v:.2f}" for v in t) if t else "?")
        + f" track={r.get('trackingState')} map={r.get('worldMapping')}"
        + f" planes={dict(planes)} feat={len((r.get('featurePoints') or {}).get('ids') or [])}"
        + f" iso={r.get('iso', 0):.0f} exp={r.get('exposureDurationSeconds')}"
        + f" mesh={r.get('meshAnchorCount')}"
    )


def build_prompt(rows):
    stripped = [strip(r) for r in rows]
    raw = "\n".join(json.dumps(r, separators=(",", ":")) for r in stripped)
    digest = "\n".join(digest_line(i, r) for i, r in enumerate(rows))
    questions = "\n".join(f"{n}. {q}" for n, q in enumerate(QUESTIONS, 1))
    prompt = (
        "You are given the complete per-frame metadata of one LiDAR room scan "
        "(GPS and absolute timestamps removed). First a compact digest, then "
        "the full stripped metadata.jsonl. Answer every question from this "
        "data only, cite frame indices, and say 'not in data' rather than "
        "inventing objects or geometry.\n\nQUESTIONS\n" + questions
        + "\n\nDIGEST\n" + digest
        + "\n\nFULL METADATA\n" + raw
    )
    return prompt


def call_savant(prompt):
    key = os.environ.get("SUBQ_API_KEY")
    if not key:
        raise SystemExit("SUBQ_API_KEY is not set; refusing to call the API.")
    body = json.dumps({
        "model": MODEL,
        "messages": [{"role": "user", "content": prompt}],
    }).encode()
    req = urllib.request.Request(
        ENDPOINT, data=body,
        headers={"Authorization": f"Bearer {key}",
                 "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=600) as resp:
        return json.loads(resp.read())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("metadata", help="path to metadata.jsonl")
    ap.add_argument("--call", action="store_true",
                    help="actually call SubQ Savant (needs SUBQ_API_KEY)")
    args = ap.parse_args()

    rows = load(args.metadata)
    truth = ground_truth(rows)
    prompt = build_prompt(rows)
    stats = {
        "ground_truth": truth,
        "prompt_chars": len(prompt),
        "prompt_tokens_rough_chars_div_4": len(prompt) // 4,
        "fits_4m_context_rough": len(prompt) // 4 < 4_000_000,
        "estimated_input_cost_usd_at_0_10_per_m": round(len(prompt) / 4 / 1e6 * 0.10, 3),
        "private_keys_stripped": sorted(PRIVATE_KEYS),
    }
    print(json.dumps(stats, indent=2, ensure_ascii=False))
    if args.call:
        result = call_savant(prompt)
        print("\n--- Savant reply ---")
        print(result["choices"][0]["message"]["content"])
        print("\n--- usage ---")
        print(json.dumps(result.get("usage"), indent=2))


if __name__ == "__main__":
    sys.exit(main())
