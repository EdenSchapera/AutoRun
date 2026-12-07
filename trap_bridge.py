"""In-process Igor wave adapter for the top-camera detector and tracker.

Igor waves are indexed [x][y]; detection arrays are indexed [y, x].
The public ``analyze_wave`` returns two homogeneous NumPy arrays, directly
assignable to existing Igor waves with the Python operation's ``array`` flag.
Importing this module outside Igor is safe for offline testing.
"""

import numpy as np
from datetime import datetime, timezone

from streak_detection import _prepare_image, detect_with_settings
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


class BackgroundCollection:
    """Bounded-memory average and blank-frame noise estimate in Igor [x, y] order."""

    def __init__(self, calibrate=True, settings=None, settings_path=SETTINGS_PATH):
        self.calibrate = bool(calibrate)
        self.settings_path = settings_path
        self.settings = (settings if settings is not None
                         else load_settings(settings_path, allow_stale=True)) if calibrate else None
        self.mean = None
        self.max_blurred = None
        self.max_frame_index = None
        self.count = 0
        self.threshold = None
        self.noise_peak = None
        self.peak_xy = None
        self.peak_frame_index = None
        self.peak_residual_xy = None

    def add(self, frame_xy):
        frame = np.asarray(frame_xy)
        if (frame.ndim != 2 or min(frame.shape) < 1
                or not np.issubdtype(frame.dtype, np.number)
                or not np.isfinite(frame).all()):
            raise ValueError("Background requires finite, nonempty 2D camera frames.")
        if self.mean is not None and frame.shape != self.mean.shape:
            raise ValueError("Background frames must be equally sized.")
        frame = frame.astype(np.float64)
        if self.calibrate:
            blurred, _ = _prepare_image(
                frame.T, self.settings["gaussian_sigma"], self.settings["roi_enabled"],
                250, self.settings["roi_ymin"], self.settings["roi_ymax"])
            if self.max_blurred is None:
                self.max_blurred = blurred.copy()
                self.max_frame_index = np.ones(blurred.shape, dtype=np.int32)
            else:
                higher = blurred > self.max_blurred
                self.max_frame_index[higher] = self.count + 1
                np.maximum(self.max_blurred, blurred, out=self.max_blurred)
        self.count += 1
        if self.mean is None:
            self.mean = frame.copy()
        else:
            self.mean += (frame - self.mean) / self.count

    def finish(self, duration_seconds, elapsed_seconds):
        if (not np.isfinite(duration_seconds) or duration_seconds <= 0
                or not np.isfinite(elapsed_seconds) or elapsed_seconds <= 0
                or self.count < 2):
            raise ValueError("Background collection needs a positive duration and at least two frames.")
        if self.calibrate:
            blurred_mean, roi_mask = _prepare_image(
                self.mean.T, self.settings["gaussian_sigma"], self.settings["roi_enabled"],
                250, self.settings["roi_ymin"], self.settings["roi_ymax"])
            # Gaussian blur is linear. The per-pixel maximum of blurred frames
            # minus blurred(mean) equals the largest signed residual at that pixel.
            residual = self.max_blurred - blurred_mean
            # The same blurred signed residual used to set the threshold.
            # Outside-ROI maxima cannot be the reported calibration peak.
            y, x = np.unravel_index(
                np.argmax(np.where(roi_mask, residual, -np.inf)), residual.shape)
            self.noise_peak = float(residual[y, x])
            self.peak_xy = (int(x), int(y))
            self.peak_frame_index = int(self.max_frame_index[y, x])
            self.peak_residual_xy = np.where(roi_mask, residual, np.nan).T.copy()
            self.threshold = max(1.0, 1.1 * max(self.noise_peak, 0) + 1.0)
        return self.mean.copy(), np.array([self.threshold if self.calibrate else 0.0])

    def diagnostics(self):
        if not self.calibrate or self.peak_xy is None:
            raise ValueError("Finish calibration before reading its peak residual.")
        return self.peak_residual_xy.copy(), np.array([
            self.peak_xy[0], self.peak_xy[1], self.peak_frame_index,
            self.noise_peak,
        ], dtype=np.float64)

    def save_threshold(self, duration_seconds, elapsed_seconds):
        if not self.calibrate or self.threshold is None:
            raise ValueError("Finish calibration before saving its threshold.")
        save_calibration(
            self.threshold, self.settings_path,
            calibrated_at=datetime.now(timezone.utc).isoformat(),
            noise_peak=self.noise_peak, image_size_xy=list(self.mean.shape),
            gaussian_sigma=self.settings["gaussian_sigma"],
            roi_enabled=self.settings["roi_enabled"],
            roi_ymin=self.settings["roi_ymin"], roi_ymax=self.settings["roi_ymax"],
            camera="top", duration_seconds=float(duration_seconds),
            elapsed_seconds=float(elapsed_seconds), frame_count=self.count,
            peak_xy=list(self.peak_xy), peak_frame_index=self.peak_frame_index,
        )


_background_collection = None


def begin_background_collection(calibrate=True):
    global _background_collection
    _background_collection = BackgroundCollection(calibrate=calibrate)


def add_background_wave(path):
    import igorpro

    if _background_collection is None:
        raise ValueError("Background collection has not started.")
    _background_collection.add(igorpro.wave(path).asarray())


def finish_background_collection(duration_seconds, elapsed_seconds):
    if _background_collection is None:
        raise ValueError("Background collection has not started.")
    return _background_collection.finish(duration_seconds, elapsed_seconds)


def background_diagnostics():
    if _background_collection is None:
        raise ValueError("Background collection has not started.")
    return _background_collection.diagnostics()


def save_background_threshold(duration_seconds, elapsed_seconds):
    if _background_collection is None:
        raise ValueError("Background collection has not started.")
    _background_collection.save_threshold(duration_seconds, elapsed_seconds)


def cancel_background_collection():
    global _background_collection
    _background_collection = None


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
