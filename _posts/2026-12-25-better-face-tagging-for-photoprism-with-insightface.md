---
layout: post
title: "Replacing PhotoPrism's built-in face tagging with an InsightFace pipeline"
categories:
tags:
 - AI
 - Machine Learning
 - Architecture
excerpt: |
  PhotoPrism's built-in face recognition and auto-labeling struggled on a 63,000-photo library and slowed indexing down dramatically. Here is how I disabled both, built a lightweight InsightFace pipeline using only PhotoPrism's REST API and cached thumbnails, and iterated on precision, recall, and human-in-the-loop review.
---

Over the years my self-hosted PhotoPrism library grew to roughly **63,000 active images**. Two pain points eventually pushed me to rethink how faces and labels were handled:

1. **Built-in face detection and auto-labeling were slow and noisy.** Indexing took ages with TensorFlow classification and face recognition enabled, and the resulting labels contained too many false positives and low-value generic tags to be useful.
2. **Forking PhotoPrism to swap models was not worth the maintenance.** I wanted a decoupled, lightweight sidecar that leaves original photo files untouched, writes no `.xmp` sidecars, and uses only PhotoPrism's local REST API — zero database credentials required.

What I ended up building is an incremental **InsightFace** (`det_10g.onnx` + `w600k_r50.onnx`) face tagger that runs on CPU, reads PhotoPrism's already-cached thumbnails, writes native PhotoPrism labels (`person-<slug>`, `has-face`, `has-unknown`, `unknown-NN`), and improves over time through a human-in-the-loop review workflow.

#### Contents

- [Why not just switch to Immich?](#why-not-just-switch-to-immich)
- [Architecture overview](#architecture-overview)
- [1. Preparation: disabling built-in detection and keeping photos clean](#1-preparation-disabling-built-in-detection-and-keeping-photos-clean)
- [2. Building the reference bank from existing markers](#2-building-the-reference-bank-from-existing-markers)
- [3. Matching rules: precision over recall](#3-matching-rules-precision-over-recall)
- [4. Measuring progress on a real benchmark](#4-measuring-progress-on-a-real-benchmark)
- [5. The human-in-the-loop workflow](#5-the-human-in-the-loop-workflow)
- [6. Gotchas and real bugs we hit](#6-gotchas-and-real-bugs-we-hit)
- [Trade-offs and next steps](#trade-offs-and-next-steps)
- [Conclusion](#conclusion)

## Why not just switch to Immich?

Immich is the obvious alternative whenever PhotoPrism's built-in ML comes up — it ships strong face recognition (also InsightFace-based), fast mobile apps, and an active release cycle.

If I were starting from scratch today, I would seriously consider Immich. For an existing 63,000-photo library, though, switching meant taking on a much larger migration than fixing the one piece that actually bothered me:

- **Existing workflow and curation.** My folder layout, sync pipeline, curated albums, and `photoprism-slideshow` setup on my photo frames already work cleanly with PhotoPrism. Moving everything to a new platform means re-importing, re-checking duplicates, recreating curation work, and rebuilding the photo-frame integration.
- **External file ownership.** PhotoPrism treats the existing directory tree as the source of truth without reorganizing it or introducing its own storage model. I wanted to keep my files plain and portable.
- **Smaller blast radius.** Writing a ~300-line Python sidecar against PhotoPrism's REST API solves the exact problem — better face tagging and fast indexing — in an afternoon, while remaining completely reversible and decoupled from PhotoPrism upgrades.
- **Same underlying models.** Under the hood, Immich uses the same InsightFace family (`SCRFD` + `ArcFace`). Running it as a standalone sidecar even lets me add custom rules that general-purpose photo apps don't expose — like birth-year guards, year-proximity nudges, tiered label priorities, and keeping a separate backup of human-verified hard cases.

## Architecture overview

The pipeline is three small Python scripts using only `onnxruntime`, `numpy`, `pillow`, and `sqlite3` (no PyTorch, no GPU, no external vector DB):

- `face_engine.py`: pure-NumPy/Pillow wrapper around InsightFace SCRFD (`det_10g.onnx`) and ArcFace (`w600k_r50.onnx`).
- `tag_photos.py`: pulls active image lists from PhotoPrism's REST API, detects and embeds faces from cached `_1280x1024_fit.jpg` thumbnails (falling back to `_720x720_fit.jpg`), matches against `refs.npz`, posts labels via the API, and records processed photos and unmatched face embeddings in a local SQLite WAL database (`state.db`).
- `manage_unknowns.py`: clusters unmatched face embeddings across all batches into recurring `unknown-NN` labels, supports renaming a cluster into a real person (`person-<slug>`), and syncs label priorities so important people sort to the top.

```mermaid
graph LR
    PP["PhotoPrism<br/>REST API &amp; Cache"] -->|"GET /api/v1/photos"| Tagger["tag_photos.py"]
    Cache["Cached thumbnails<br/>(1280x1024 / 720x720)"] --> Tagger

    subgraph Pipeline["InsightFace Sidecar (CPU)"]
        Tagger --> Det["SCRFD det_10g.onnx<br/>(detect + 5-pt align)"]
        Det --> Rec["ArcFace w600k_r50.onnx<br/>(512-d L2 embedding)"]
        Rec --> Match["Cosine match vs refs.npz<br/>(+ year nudge &amp; guards)"]
        Match -->|"unmatched"| DB["state.db (SQLite WAL)<br/>processed + unknown_faces"]
        DB --> Cluster["manage_unknowns.py<br/>cluster &amp; rename"]
        Cluster -->|"append embeddings"| Refs["refs.npz<br/>(+ manual_refs.npz)"]
        Refs --> Match
    end

    Match -->|"POST /photos/:uid/label"| PP
    Cluster -->|"unknown-NN / person-slug"| PP
```

Running it purely over PhotoPrism's local HTTP API keeps the architecture clean: no SQL queries against PhotoPrism's schema, no database passwords, and zero mutations to the original image files or directory tree.

## 1. Preparation: disabling built-in detection and keeping photos clean

Before running the new tagger, I disabled both built-in face detection and built-in TensorFlow auto-labeling in PhotoPrism (`PHOTOPRISM_DISABLE_FACES=true` and `PHOTOPRISM_DISABLE_CLASSIFICATION=true`). Indexing immediately sped up dramatically.

I also cleared out the old low-quality auto-generated labels while keeping the existing confirmed face markers long enough to export a seed file (`seed_markers.tsv`, ~32,000 confirmed markers). Those markers were only used once to bootstrap the reference bank — after that, the tagger runs completely independently.

For label taxonomy, I used prefixed labels so people and metadata never collide with regular PhotoPrism tags:

| Label pattern | Purpose | Priority |
|---|---|---:|
| `person-<slug>` (core family) | Highest-priority people | 100 |
| `person-<slug>` (extended family) | Secondary-priority people | 50 |
| `person-<slug>` (everyone else) | Friends, acquaintances | 10 |
| `has-face` | Filter photos containing any face | 5 |
| `unknown-NN` | Recurring unclustered person (>= 5 photos) | 2 |
| `has-unknown` | Photos with remaining unclustered unknown faces | 1 |

PhotoPrism hides labels with `priority = 0` from the main **Library → Labels** view by default, so explicitly assigning tiered priorities makes the UI both visible and cleanly ordered.

## 2. Building the reference bank from existing markers

Instead of retraining a neural network, the tagger uses **frozen pretrained embeddings** and stores a compact NumPy matrix in `refs.npz` (`embs`, `names`, `years`).

Three design choices made a huge difference here:

1. **Higher-resolution thumbnails (`1280x1024` over `720x720`).** Swapping from `720px` to `1280x1024` cached thumbnails immediately sharpened small and background faces with minimal runtime impact.
2. **Diverse multi-year sampling.** For core family members, the builder samples up to **25 diverse markers per year** (up to 30 for extended family, 12 for everyone else), rather than just picking the biggest frontal portraits.
3. **Outlier filtering and birth-year guards.** Seed markers exported from an existing photo library inevitably contain some mislabels. Dropping any candidate whose best same-person cosine similarity is below `0.38` filters out obvious noise, and a simple `MIN_BIRTH_YEAR` guard prevents a younger sibling from ever matching photos taken before they were born.

```mermaid
flowchart LR
    Seeds["seed_markers.tsv<br/>(~32k markers)"] --> Filter["Birth-year guard &amp;<br/>per-year diversity sampling"]
    Filter --> Embed["SCRFD IoU match +<br/>ArcFace 512-d embed"]
    Embed --> Outlier["Outlier filter<br/>(same-person sim >= 0.38)"]
    Outlier --> Bank["refs.npz<br/>(2,290 embeddings / 105 people)"]
    Manual["manual_refs.npz<br/>(human-verified hard cases)"] --> Bank
```

On CPU, matching a 512-dim embedding against a few thousand references is a single matrix-vector dot product (`ref_embs @ emb`) — **well under 1 millisecond per face**, negligible compared to ONNX detection and embedding.

## 3. Matching rules: precision over recall

With family photos — especially young siblings and cousins who look very similar — a false positive is much more annoying than a missed tag. I settled on a tiered rule that requires either high raw similarity or a clear margin over the runner-up person:

```python
if best_sim >= 0.55:
    return best_person, best_sim
if best_sim >= 0.45 and margin >= 0.05:
    return best_person, best_sim
if face_px < 60 and best_sim >= 0.40 and margin >= 0.07:
    return best_person, best_sim
if top5_unanimous and best_sim >= 0.40:
    return best_person, best_sim
if top5_unanimous and best_sim >= 0.38 and margin >= 0.08:
    return best_person, best_sim
return None, best_sim
```

Two additional refinements helped real-world accuracy:

- **Gentle year-proximity nudge for ranking and margin.** Reference embeddings carry their capture year. Comparing a photo against references from the same era gets a small nudge (`+0.02` same year, `+0.01` within 1 year, `-0.01` for 4+ years apart) **for ranking and margin calculation only**. Raw cosine similarity still gates every hard threshold so same-year noise cannot sneak through.
- **Label posting order.** PhotoPrism uses the first/lowest-uncertainty label when generating photo titles. Posting `person-*` labels first (`Uncertainty=25`), then `has-unknown` (`Uncertainty=50`), and `has-face` last (`Uncertainty=50`) prevents generic meta-labels from taking over titles.

## 4. Measuring progress on a real benchmark

Instead of trusting leave-one-out validation on clean seed markers (which easily looks like 99%+), I evaluated changes on a **fixed set of 30 manually labeled candid photos** covering group shots, side angles, and lookalike siblings:

| Iteration | Ref bank size | Precision | Recall | TP | FP | FN |
|---|---:|---:|---:|---:|---:|---:|
| Initial diverse seed bank (`w600k_r50`) | 1,300 | 93.3% | 29.8% | 14 | 1 | 33 |
| Larger multi-angle seed bank (`w600k_r50`) | 2,290 | 96.0% | 51.1% | 24 | 1 | 23 |
| + Mild year-proximity nudge (`+0.02/+0.01/-0.01`) | 2,290 | 96.2% | 53.2% | 25 | 1 | 22 |
| **`glintr100` (seed-only + year nudge)** | **2,300** | **96.8%** | **63.8%** | **30** | **1** | **17** |

Simply expanding the reference bank from 1,300 to 2,290 diverse embeddings — with **zero threshold changes** — nearly doubled true positives (`14 → 24`) and *improved* precision.

```mermaid
xychart-beta
    title "30-Photo Candid Benchmark: Precision vs. Recall (%)"
    x-axis ["r50 (1,300)", "r50 (2,290)", "r50 + yr nudge", "glintr100 + yr"]
    y-axis "Score (%)" 0 --> 100
    bar [29.8, 51.1, 53.2, 63.8]
    line [93.3, 96.0, 96.2, 96.8]
```

*(Bars show **Recall**, line shows **Precision** — both improved together at every step.)*

### Why young kids miss more often than adults

Looking at the reference similarity matrix explained why one young child accounted for the majority of misses:

| Subject (anonymized) | Refs whose #1 match is someone else | Runner-up margin `< 0.05` |
|---|---:|---:|
| Child A (younger sibling) | **12%** | **23%** |
| Child B (older sibling) | 7% | 9% |
| Adult A | 4% | 4% |
| Adult B | 0% | 0% |

Pretrained ArcFace models are trained primarily on adults. Young kids have rapidly changing features, lower baseline cosine similarities (`0.25–0.45` vs. `0.60+` for adults), and strong resemblance to siblings — so the margin check intentionally holds back borderline detections rather than swapping siblings.

```mermaid
xychart-beta
    title "Reference Ambiguity: Young Kids vs. Adults (%)"
    x-axis ["Child A (younger)", "Child B (older)", "Adult A", "Adult B"]
    y-axis "Refs (%)" 0 --> 25
    bar [12, 7, 4, 0]
    line [23, 9, 4, 0]
```

*(Bars show **#1 match is another person**, line shows **runner-up margin < 0.05**.)*

## 5. The human-in-the-loop workflow

Rather than running all 63,000 photos unattended and inheriting thousands of questionable tags, I run **1,000-photo manual batches** and review the `has-unknown` and `unknown-NN` labels between runs.

The faces that land in `has-unknown` are actually the **highest-value training data you can get**: unlike random frontal seed portraits, they are guaranteed clean (human-verified) *and* they are the exact hard angles, expressions, and lighting conditions where the model was weak.

```mermaid
sequenceDiagram
    participant U as Reviewer
    participant PP as PhotoPrism UI
    participant CLI as Scripts and state.db
    participant Bank as manual_refs.npz and refs.npz

    U->>CLI: Run 1000-photo batch
    CLI->>PP: Tag person, unknown-NN, and has-unknown
    U->>PP: Review has-unknown and unknown-NN
    U->>CLI: Rename cluster (unknown-NN to Name)
    CLI->>Bank: Append up to 15 best embeddings
    CLI->>PP: Replace unknown-NN with person-slug
    U->>CLI: Verify unambiguous hard misses
    CLI->>Bank: Save to manual_refs.npz and merge into refs.npz
```

Two rules keep manual enrollment safe without drawing bounding boxes by hand:

- **Strict process of elimination.** A manually corrected photo is auto-enrolled **only** when there are no unknown people on it and **exactly 1 missing person corresponds to exactly 1 unmatched detected face** (with `det_score >= 0.60` and face size `>= 32px`). Group shots with extra kids, overlapping faces, and AI-filtered images are skipped.
- **Separate `manual_refs.npz` backup.** Keeping human-verified embeddings in their own file (and backing it up alongside `refs.npz` and `state.db`) ensures a future full rebuild of `refs.npz` never wipes out hours of manual curation.

Across the first few review passes, this added **93 high-signal manual embeddings** — most of which already had the right person ranked #1, just sitting below threshold or blocked by a close sibling margin.

## 6. Gotchas and real bugs we hit

Building this on a live 63k-photo library surfaced several subtle issues worth documenting:

- **SCRFD anchor reshaping bug.** Early in development, `np.stack([centers] * num_anchors, axis=1)` scrambled anchor x-coordinates instead of duplicating them per anchor (`axis=2`). Fixing that single axis jumped seed-marker IoU match rate from **13% to 95.8%**.
- **PhotoPrism `merged=true` pagination stops early if you check `len(batch) < page_size`.** Calling `/api/v1/photos?count=1000&offset=N&merged=true` can return fewer than 1,000 rows (e.g., 965 or 993) well before the end of the library because photo stacks merge *after* SQL `LIMIT`. You have to stop only on an empty batch (`not batch`) and deduplicate UIDs.
- **Stale `unknown-NN` labels after re-clustering.** Because `unknown_faces` accumulates across all batches and gets re-clustered and ranked largest-first every run, cluster numbers shift (`unknown-42` in batch 2 is not the same person as `unknown-42` in batch 5). Forgetting to strip old `unknown-NN` assignments before applying new ones left **647 stale label assignments** in PhotoPrism, making clean clusters look hopelessly mixed in the UI.
- **Redundant `has-unknown` tags on clustered photos.** If a photo's only unknown face is already assigned to `unknown-NN`, keeping `has-unknown` creates extra review noise. The clusterer now drops `has-unknown` only when a `LEFT JOIN` confirms **no unclustered `unknown_faces` remain** on that photo.
- **SQLite lock contention causing duplicate enrollments.** Running the rename CLI while a tagging batch held a 200-photo SQLite transaction threw `database is locked` *after* the new embeddings had already been appended to `refs.npz`. Retrying enrolled the same faces twice and left the old cluster in `state.db` to reappear under a new number. Fixes: commit per photo in WAL mode, add `busy_timeout=60000`, and write `refs.npz` strictly **after** `conn.commit()`.
- **HTTP 404 on label deletion.** PhotoPrism returns `404` when `DELETE /photos/:uid/label/:id` targets a label that is already absent; treat `404` as a clean no-op rather than a warning.
- **`GET /photos/:uid` nests the file hash.** Unlike the list endpoint (`/api/v1/photos`), the detail endpoint returns the hash at `Files[0].Hash` rather than top-level `Hash`.
- **Title length limit (HTTP 500).** Large group photos with many people can exceed PhotoPrism's title column limit when formatting labels into titles. Truncating generated titles cleanly to 100 characters avoids 500 errors.
- **Never mix embeddings from different backbones.** Switching from `w600k_r50` to `glintr100` means stored `unknown_faces` vectors must be migrated (re-embedded) before clustering or enrolling new people — otherwise dot products compare incompatible spaces.

## Trade-offs, polish, and next steps

- **Clean, group-aware photo titles:** PhotoPrism auto-generates titles like `Person-Name / City / 2026`. Replacing only titles that start with `Person-` (setting `TitleSrc: "manual"` and preserving ` / Location / Year`) keeps custom titles untouched and makes slideshows readable. Large groups collapse naturally: all core family members become **`Family`** (with `Family & relatives`, `Family & collaborators`, or `Family & friends`), smaller groups list explicit names, and work-only groups become **`Collaborators`**. Across the existing library, a one-time pass cleaned **1,782** `Person-*` titles.
- **Keeping personal names out of git:** Rather than hardcoding family tiers, work contacts, or birth-year guards in Python, everything lives in a runtime `people.json` file (plain names only — slugified automatically) backed up alongside `refs_r100.npz`, `manual_refs.npz`, and `state.db`. It also lets you adjust priorities or add colleagues without touching code.
- **Migrating `unknown_faces` from `w600k_r50` to `glintr100`:** Re-embedding only the *matched* stored faces (rather than every face in a crowd photo) kept migration fast (~40 minutes) and preserved partial 2–4-photo counts for recurring unknowns. Across the full migration, `glintr100` updated **1,280** stored faces and automatically **rescued 211 known faces** that `w600k_r50` had missed.
- **Full 63k backfill finished cleanly:** Running **5,000-photo chunks** with clustering, priority sync, and WAL-safe online SQLite backups between chunks completed **63,412 active images** in ~25 hours of wall time (`1d 19h 54m` CPU, `10.1G` peak RAM), finishing with **2,882 reference embeddings across 145 people** and **549 ignored embeddings**. Subsequent review passes have since grown the bank to **2,962 embeddings across 158 people** (`163` tracked across `13` groups in `people.json`) and **632 ignored embeddings**.
- **Retroactive sweep on rename:** Because unmatched face embeddings from every processed photo stay stored in `state.db`, renaming an `unknown-NN` cluster also sweeps all remaining `unknown_faces` against the newly enrolled embeddings (`best_sim >= 0.58`) with a single matrix multiply — labeling earlier singleton/borderline appearances of that person immediately without re-embedding any images.
- **Switched directly to `glintr100.onnx`:** Rather than running a heavier two-model cascade, benchmarking showed that using **`glintr100.onnx`** (ResNet-100 trained on Glint360K) as the primary embedder beat both `w600k_r50` alone and the cascade on both precision and recall (**96.8% / 63.8%** on the seed-only benchmark, and **17 rescued faces** across a sample of 60 `has-unknown` photos).

## 7. What the full backfill taught us

Running across the entire 63k-photo library — and reviewing real false positives as they appeared — surfaced patterns that no small benchmark would have caught:

- **Most false positives came from bad refs, not bad thresholds.** Nearest-neighbor audits of the reference bank exposed three distinct failure modes:
  - *Poisoned cluster renames*: renaming a mixed sibling cluster enrolled wrong-person vectors with `year=unknown`, causing confident cross-sibling mislabels (`0.62–0.66`). Fixing the rename command to record each face's **actual capture year** from PhotoPrism keeps the year-proximity nudge working properly.
  - *Hubness outliers*: a handful of blurry or side-profile refs whose closest neighbor out of 2,700+ embeddings was only `~0.38–0.49` acted as magnets for tiny background faces across unrelated events. Dropping those outliers and skipping faces below `24px` (plus requiring `sim >= 0.55` whenever `det_score < 0.70`) eliminated the whole class of noise.
  - *Split identities under one label*: one person's refs turned out to be **two completely disjoint clusters** with zero overlap between them (an adult from 2014–2016 and a child sharing the same first name from 2017–2023). A simple NN check catches these immediately.
- **Fix bad dates in PhotoPrism, not in the tagger.** Auditing `Year` against folder names across 63,413 images uncovered **1,825 mismatches** (mostly missing-EXIF fallbacks and camera-clock resets). Fixing them directly in PhotoPrism via API — including moving the remaining ambiguous batch into a temporary review album — keeps both the timeline and `min_birth_year` (`YYYY-MM` precision) honest without path-based workarounds.
- **Newborns are an ArcFace blind spot.** Pretrained models struggle to link newborn faces to older toddler/kid refs, so baby photos rarely cluster on their own. Enrolling a handful of crisp single-face newborn anchors with their real capture year bridges that gap.
- **Hide single-event clusters instead of ignoring every wedding guest.** Requiring at least **2 distinct folders or capture days** (`min_events=2`) before showing an `unknown-NN` cluster is completely non-destructive (faces stay in `state.db` and automatically promote if someone recurs at a second event), and it immediately cut the review queue by **58%** (**115 → 48** clusters — and down to **32** after one pass with the review sheet).

```mermaid
xychart-beta
    title "Unknown Cluster Review Queue"
    x-axis ["All active (>=5 photos)", "Multi-event (min_events=2)", "After contact-sheet pass"]
    y-axis "Clusters" 0 --> 130
    bar [115, 48, 32]
```
- **Group-driven priorities & negative priority hiding.** PhotoPrism hides labels with `Priority < 0` from the default Labels grid while keeping them searchable via `label:<slug>`. Storing 13 named groups in `people.json`, requiring a `<group>` when renaming any `unknown-NN` cluster, and syncing positive tiers (`core_family` at `100` down to `work` at `-1`, distant groups at `-1`..`-4`, `unknown-*` at `-5`, `has-face` at `-10`) turned a cluttered 200-label page into a clean family view.
- **Review tooling pays off fast.** Adding a small CLI to generate a **cropped-face contact sheet (PNG + HTML)** — showing 4 actual face crops per cluster, date range, top folder, and closest ref match — removes the guesswork from group photos where multiple `unknown-NN` clusters share the exact same image. Supporting both **rename and merge** of already-enrolled people (including zero-ref PhotoPrism-only labels) and filling completely empty titles (`212` updated) rounded out the cleanup workflow.

## Conclusion

Moving face recognition out of PhotoPrism into a small, API-driven InsightFace sidecar paid off immediately: PhotoPrism indexing is fast again, original files stay untouched, and precision sits above 96% on candid family photos while recall keeps climbing with each manual review batch.

The biggest takeaway wasn't model choice — it was **data hygiene and feedback loops**: fixing anchor alignment, using higher-resolution thumbnails, sampling diverse multi-year refs, cleaning stale cluster labels, and feeding verified hard misses back into a persistent manual reference pool delivered far larger real-world gains than tweaking thresholds ever could.
