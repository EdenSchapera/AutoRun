"""Match already detected streak regions between adjacent images."""

import json
import math
from pathlib import Path

import numpy as np
from scipy.optimize import linear_sum_assignment

def load_tracking_settings(path):
    cfg = json.loads(Path(path).read_text(encoding="utf-8"))
    positive = ("position_scale_px", "relative_length_scale", "length_floor_px", "maximum_displacement_px")
    for key in positive:
        if not isinstance(cfg[key], (int, float)) or not math.isfinite(cfg[key]) or cfg[key] <= 0:
            raise ValueError(f"{key} must be a positive finite number")
    for key in ("position_weight", "minimum_match_score", "ambiguity_margin"):
        if not isinstance(cfg[key], (int, float)) or not math.isfinite(cfg[key]) or not 0 <= cfg[key] <= 1:
            raise ValueError(f"{key} must be between 0 and 1")
    return cfg


def box_center(region):
    x0, y0, x1, y1 = region["bbox_xyxy"]
    return ((x0 + x1) / 2, (y0 + y1) / 2)


def score_pair(previous, current, cfg):
    x0, y0 = box_center(previous)
    x1, y1 = box_center(current)
    distance = math.hypot(x1 - x0, y1 - y0)
    a, b = previous["bbox_diagonal_px"], current["bbox_diagonal_px"]
    length_change = abs(a - b) / max(a, b, cfg["length_floor_px"])
    pos = math.exp(-0.5 * (distance / cfg["position_scale_px"]) ** 2)
    length = math.exp(-0.5 * (length_change / cfg["relative_length_scale"]) ** 2)
    score = cfg["position_weight"] * pos + (1 - cfg["position_weight"]) * length
    return {"score": score, "distance_px": distance, "relative_length_change": length_change,
            "eligible": distance <= cfg["maximum_displacement_px"]}


def boxes_overlap(a, b):
    a, b = a["bbox_xyxy"], b["bbox_xyxy"]
    return a[0] <= b[2] and b[0] <= a[2] and a[1] <= b[3] and b[1] <= a[3]


def assign(previous, current, cfg, next_id):
    """Match all regions globally; return tracked regions, complete scores and next ID."""
    m, n = len(previous), len(current)
    pairs = [[score_pair(p, c, cfg) for p in previous] for c in current]
    # Dummy rows/columns allow either side to remain unmatched. Subtracting the
    # minimum score ensures matches below threshold are never forced.
    weights = np.zeros((m + n, m + n))
    if m and n:
        weights[:n, :m] = -1e6
        for j in range(n):
            for k in range(m):
                pair = pairs[j][k]
                if pair["eligible"] and pair["score"] >= cfg["minimum_match_score"]:
                    weights[j, k] = pair["score"] - cfg["minimum_match_score"] + 1e-12
        rows, cols = linear_sum_assignment(weights, maximize=True)
        chosen = {j: k for j, k in zip(rows, cols) if j < n and k < m and weights[j, k] > 0}
    else:
        chosen = {}
    tracked = []
    for j, region in enumerate(current):
        candidates = []
        for k, prev in enumerate(previous):
            candidates.append({"previous_region_label": prev["label"], "track_id": prev["track_id"],
                               **pairs[j][k]})
        candidates.sort(key=lambda p: p["score"], reverse=True)
        item = {**region, "candidates": candidates, "crossing_with": []}
        if j not in chosen:
            item.update(track_id=next_id, matched_previous_region=None, pair_score=None,
                        match_margin=None, status="new", flags=[])
            next_id += 1
        else:
            k = chosen[j]
            pair = pairs[j][k]
            # Include competitors for both the chosen current and previous region.
            alternatives = [p["score"] for idx, p in enumerate(pairs[j])
                            if idx != k and p["eligible"]]
            alternatives += [pairs[idx][k]["score"] for idx in range(n)
                             if idx != j and pairs[idx][k]["eligible"]]
            margin = pair["score"] - max(alternatives) if alternatives else None
            ambiguous = margin is not None and margin < cfg["ambiguity_margin"]
            item.update(track_id=previous[k]["track_id"], matched_previous_region=previous[k]["label"],
                        pair_score=pair["score"], match_margin=margin,
                        status="ambiguous" if ambiguous else "matched", flags=[])
            if ambiguous:
                item["flags"].append("competing_match")
            eligible_scores = [p["score"] for p in pairs[j] if p["eligible"]]
            if eligible_scores and pair["score"] < max(eligible_scores) - 1e-12:
                item["flags"].append("global_assignment_not_best_local")
        tracked.append(item)

    # Mark overlapping boxes and near-tied cross-assignment alternatives mutually.
    crossings = []
    for i in range(n):
        for j in range(i + 1, n):
            reasons = []
            if boxes_overlap(tracked[i], tracked[j]):
                reasons.append("overlapping_boxes")
            if i in chosen and j in chosen:
                ki, kj = chosen[i], chosen[j]
                cross_i, cross_j = pairs[i][kj], pairs[j][ki]
                if (cross_i["eligible"] and cross_j["eligible"]
                        and pairs[i][ki]["score"] - cross_i["score"] < cfg["ambiguity_margin"]
                        and pairs[j][kj]["score"] - cross_j["score"] < cfg["ambiguity_margin"]):
                    reasons.append("competing_assignments")
            if reasons:
                for a, b in ((i, j), (j, i)):
                    tracked[a]["crossing_with"].append(tracked[b]["track_id"])
                    tracked[a]["flags"].extend(reasons)
                    if tracked[a]["status"] == "matched":
                        tracked[a]["status"] = "ambiguous"
                crossings.append({"track_ids": [tracked[i]["track_id"], tracked[j]["track_id"]],
                                  "reasons": reasons})
    matrix = [{"current_region_label": current[j]["label"], "candidates": pairs[j]}
              for j in range(n)]
    return tracked, matrix, crossings, next_id


def track_regions(previous_regions, current_regions, tracking_settings, next_id=1):
    """Match current detections against previously labeled regions."""
    current, matrix, crossings, next_id = assign(
        previous_regions, current_regions, tracking_settings, next_id)
    matched_ids = {region["track_id"] for region in current}
    frame = {"regions": current, "previous_region_labels": [region["label"] for region in previous_regions],
             "pairwise_scores": matrix, "crossings": crossings,
             "missing_track_ids": [region["track_id"] for region in previous_regions
                                   if region["track_id"] not in matched_ids]}
    return frame, next_id
