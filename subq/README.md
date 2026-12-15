# ScanMemory: one LiDAR scan, one long-context request

Part of [lidar-scanner-ios](https://github.com/1155194577/lidar-scanner-ios).
Built with SubQ Savant for the Contextmaxxing Competition. #BuiltWithSavant #contest

## Idea

A Sensor Recording bundle from this app contains per-frame metadata for a whole
room scan: camera pose, ARKit plane classifications, sparse feature points,
exposure/ISO/white-balance lock state, tracking state. That is a *temporal*
dataset — the interesting questions are cross-frame ("when did the seat plane
first appear?", "did exposure stay locked for all 988 frames?", "what was the
full camera trajectory?"). Chunked RAG cannot answer those reliably, because
the answer depends on seeing every frame at once.

SubQ Savant's long context lets us put the entire scan's metadata into **one
request** and ask cross-frame questions, then verify every answer against
deterministic ground truth computed locally from the same file.

## How it uses Savant

- Endpoint: `https://api.subq.ai/v1/chat/completions` (OpenAI-compatible)
- Model: `subq-savant-latest`
- GPS and absolute timestamps are stripped before sending.
- Two prompt shapes:
  - `scan_memory.py` — full stripped metadata (~10.9M chars for 988 frames).
    On our account this returned HTTP 429 (actual token count of numeric JSON
    is well above chars/4), so it is kept as the reference implementation.
  - `scan_memory_slim.py` / digest mode — one compact line per frame
    (position, tracking, planes, feature count, ISO, exposure), ~180K chars,
    streamed. This is the version that produced the results below.

## Results (988-frame scan, 16.65 s, verified vs ground truth)

| Question | Savant answer | Ground truth | Match |
|---|---|---|---|
| Frames / duration | 988, 16.65 s | 988, 16.65 s | ✅ |
| Tracking ever non-normal? | No, all normal | 988/988 normal | ✅ |
| Seat plane first frame | f186 | f186 | ✅ |
| Unknown plane first frame | f540 | f540 | ✅ |
| Trajectory start | (0.02, 0.01, 0.15) | (0.016, 0.014, 0.153) | ✅ |
| Trajectory end | (0.53, 0.00, -1.10) | (0.533, -0.001, -1.099) | ✅ |
| Bounding box | x[-0.52,0.56] y[-0.13,0.04] z[-1.55,0.16] | same | ✅ |
| ISO / exposure locked | 995.0769 / 0.01 s throughout | min=max both | ✅ |
| Max feature points | 339 at f280 | 339 at f280 | ✅ |

Ground truth is computed deterministically in `scan_memory.py` from the same
metadata file, so the model's answers are checked, not trusted.

## Run it

```bash
export SUBQ_API_KEY=...   # from console.subq.ai, never commit this
python3 subq/scan_memory.py path/to/metadata.jsonl          # ground truth only
python3 subq/scan_memory.py path/to/metadata.jsonl --call   # full-metadata request
python3 subq/scan_memory_slim.py path/to/metadata.jsonl     # slim request
```

No scan data is included in this repo; bring your own Sensor Recording bundle.
