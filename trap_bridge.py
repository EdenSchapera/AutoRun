"""In-process Igor wave adapter for the top-camera detector and tracker.

Igor waves are indexed [x][y]; detection arrays are indexed [y, x].
The public ``analyze_wave`` returns two homogeneous NumPy arrays, directly
assignable to existing Igor waves with the Python operation's ``array`` flag.
Importing this module outside Igor is safe for offline testing.
"""

import numpy as np
from datetime import datetime, timezone

from streak_detection import calibrate_empty_difference, detect_with_settings
from config.detection_config import SETTINGS_PATH, load_settings, save_calibration
from track_streaks import load_tracking_settings, track_regions
from detect_and_track import DEFAULT_TRACKING_SETTINGS


# One row per detected region, in this exact order. Boxes have inclusive ends.
COLUMNS = (
    "label", "track_id", "x0", "y0", "x1", "y1",
    "centroid_x", "centroid_y", "area_px", "diagonal_px",
    "status", "pair_score", "match_margin", "previous_label",
)
NEW, MATCHED, AMBIGUOUS = 0, 1, 2
NO_TARGET, TARGET_OK, TARGET_LOST, TARGET_AMBIGUOUS = 0, 1, -1, -2

# Meta: count, target ID, target status, target diagonal, target area,
# next ID, threshold, target center x, target center y.
META_SIZE = 9


def calibrate_array(first_xy, second_xy, settings=None, settings_path=SETTINGS_PATH):
    """Calibrate from two independent empty-trap Igor frames, 20 seconds apart."""
    first = np.asarray(first_xy)
    second = np.asarray(second_xy)
    if (first.ndim != 2 or first.shape != second.shape
            or min(first.shape) < 1):
        raise ValueError("Calibration requires two nonempty, equally sized 2D camera frames.")
    cfg = settings if settings is not None else load_settings(settings_path, allow_stale=True)
    # Convert before subtraction: unsigned camera pixels otherwise wrap below zero.
    difference_yx = (second.astype(np.float64) - first.astype(np.float64)).T
    threshold, noise_peak = calibrate_empty_difference(difference_yx, cfg)
    save_calibration(
        threshold, settings_path, calibrated_at=datetime.now(timezone.utc).isoformat(),
        noise_peak=noise_peak, image_size_xy=list(first.shape),
        gaussian_sigma=cfg["gaussian_sigma"], roi_enabled=cfg["roi_enabled"],
        roi_ymin=cfg["roi_ymin"], roi_ymax=cfg["roi_ymax"],
        camera="top", separation_seconds=20,
    )
    return threshold


def calibrate_wave(first_path, second_path):
    """Read named Igor waves and save one calibrated threshold to settings JSON."""
    import igorpro

    return calibrate_array(igorpro.wave(first_path).asarray(),
                           igorpro.wave(second_path).asarray())


def _igor_detection_settings():
    settings = load_settings()
    if settings.get("threshold_mode") != "calibrated" or settings.get("calibrated_threshold") is None:
        raise ValueError("Igor detection requires a calibrated fixed background threshold.")
    return settings


def detect_array(image_xy, detection_settings=None):
    """Detect without assigning a target or track ID; return Igor-ready arrays.

    The rows use COLUMNS so the same Igor overlay can display untracked and
    tracked detections. Column 1 is zero until tracking explicitly starts.
    """
    image_xy = np.asarray(image_xy)
    if image_xy.ndim != 2 or min(image_xy.shape) < 1:
        raise ValueError("Expected a nonempty 2D Igor image wave [x, y].")
    settings = detection_settings if detection_settings is not None else load_settings()
    _, detections, threshold = detect_with_settings(image_xy.T, settings)
    rows = []
    for region in detections.values():
        x0, y0, x1, y1 = region["bbox_xyxy"]
        x, y = region["centroid_xy"]
        rows.append([
            region["label"], 0, x0, y0, x1, y1, x, y,
            region["area_px"], region["bbox_diagonal_px"],
            NEW, np.nan, np.nan, np.nan,
        ])
    table = np.asarray(rows, dtype=np.float64).reshape(-1, len(COLUMNS))
    stats = np.asarray([
        len(rows), threshold, int(settings["roi_enabled"]),
        settings["roi_ymin"], settings["roi_ymax"],
    ], dtype=np.float64)
    return table, stats


def detect_wave(image_path):
    """Read an Igor image and detect regions without retaining tracker state."""
    import igorpro

    return detect_array(igorpro.wave(image_path).asarray(), _igor_detection_settings())


def _previous_regions(table):
    table = np.asarray(table, dtype=np.float64)
    if table.size == 0:
        return []
    if table.ndim != 2 or table.shape[1] != len(COLUMNS):
        raise ValueError(f"Expected previous regions with {len(COLUMNS)} columns.")
    result = []
    for row in table:
        result.append({
            "label": int(row[0]), "track_id": int(row[1]),
            "bbox_xyxy": [int(v) for v in row[2:6]],
            "centroid_xy": [float(v) for v in row[6:8]],
            "area_px": int(row[8]), "bbox_diagonal_px": float(row[9]),
        })
    return result


def analyze_array(image_xy, previous_table=None, next_id=1, target_id=0,
                  detection_settings=None, tracking_settings=None):
    """Detect and track a camera wave; select leftmost only when target_id is 0.

    A missing or ambiguous target is never silently replaced by another ID.
    No Igor references or tracking globals are retained between calls.
    """
    image_xy = np.asarray(image_xy)
    if image_xy.ndim != 2 or min(image_xy.shape) < 1:
        raise ValueError("Expected a nonempty 2D Igor image wave [x, y].")
    if int(next_id) != next_id or next_id < 1 or int(target_id) != target_id or target_id < 0:
        raise ValueError("Invalid tracker state.")
    settings = detection_settings if detection_settings is not None else load_settings()
    tracking = tracking_settings if tracking_settings is not None else load_tracking_settings(
        DEFAULT_TRACKING_SETTINGS)
    # Copying and transposing preserves the original camera values and orientation.
    _, detections, threshold = detect_with_settings(image_xy.T, settings)
    previous = _previous_regions(previous_table) if previous_table is not None else []
    frame, next_id = track_regions(previous, list(detections.values()), tracking, int(next_id))
    regions = frame["regions"]

    if not target_id and regions:
        target_id = min(regions, key=lambda r: (r["centroid_xy"][0], r["track_id"]))["track_id"]
        selected_now = True
    else:
        selected_now = False
    target = next((r for r in regions if r["track_id"] == target_id), None)
    if not target_id:
        target_status = NO_TARGET
    elif target is None:
        target_status = TARGET_LOST
    elif selected_now:
        target_status = TARGET_AMBIGUOUS if target["flags"] else TARGET_OK
    elif target["status"] != "matched" or target["flags"]:
        target_status = TARGET_AMBIGUOUS
    else:
        target_status = TARGET_OK

    rows = []
    for r in regions:
        x0, y0, x1, y1 = r["bbox_xyxy"]
        x, y = r["centroid_xy"]
        rows.append([
            r["label"], r["track_id"], x0, y0, x1, y1, x, y,
            r["area_px"], r["bbox_diagonal_px"],
            {"new": NEW, "matched": MATCHED, "ambiguous": AMBIGUOUS}[r["status"]],
            np.nan if r["pair_score"] is None else r["pair_score"],
            np.nan if r["match_margin"] is None else r["match_margin"],
            np.nan if r["matched_previous_region"] is None else r["matched_previous_region"],
        ])
    table = np.array(rows, dtype=np.float64).reshape(-1, len(COLUMNS))
    meta = np.array([
        len(regions), target_id, target_status,
        np.nan if target is None else target["bbox_diagonal_px"],
        np.nan if target is None else target["area_px"],
        next_id, threshold,
        np.nan if target is None else target["centroid_xy"][0],
        np.nan if target is None else target["centroid_xy"][1],
    ], dtype=np.float64)
    return table, meta


def analyze_wave(image_path, previous_path, next_id, target_id):
    """Read named Igor waves and return arrays for Igor's Python operation.

    ``igorpro.wave`` does not support free waves; both inputs must be named.
    """
    import igorpro

    image = igorpro.wave(image_path).asarray()
    previous_wave = igorpro.wave(previous_path)
    previous = np.asarray(previous_wave.asarray())

    # Igor's Python interface can return a scalar for a
    # zero-length wave. Treat it as an empty tracking history.
    if previous.ndim == 0:
        previous = np.empty((0, len(COLUMNS)), dtype=np.float64)

        # No particles have been tracked yet.
        if previous.size == 0:
            previous = np.empty((0, len(COLUMNS)), dtype=np.float64)

    return analyze_array(image, previous, next_id, target_id,
                         detection_settings=_igor_detection_settings())
