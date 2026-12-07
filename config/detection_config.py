"""Load shared default detection settings."""

import json
import math
import os
from pathlib import Path
import tempfile

SETTINGS_PATH = Path(__file__).with_name("detection_settings.json")


def load_settings(path=SETTINGS_PATH, *, allow_stale=False):
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    sigma = data["gaussian_sigma"]
    threshold = data["threshold_multiplier"]
    area = data["minimum_area_px"]
    ymin, ymax = data["roi_ymin"], data["roi_ymax"]
    mode = data.get("threshold_mode", "adaptive")
    calibrated = data.get("calibrated_threshold")
    if (not isinstance(sigma, (int, float)) or isinstance(sigma, bool)
            or not math.isfinite(sigma) or sigma < 0
            or not isinstance(threshold, (int, float)) or isinstance(threshold, bool)
            or not math.isfinite(threshold)
            or not isinstance(area, int) or isinstance(area, bool) or area < 1
            or not isinstance(data["roi_enabled"], bool)
            or not isinstance(ymin, int) or isinstance(ymin, bool)
            or not isinstance(ymax, int) or isinstance(ymax, bool)
            or ymin < 0 or ymax <= ymin
            or mode not in ("adaptive", "calibrated")
            or (calibrated is not None
                and (not isinstance(calibrated, (int, float))
                     or isinstance(calibrated, bool)
                     or not math.isfinite(calibrated) or calibrated <= 0))):
        raise ValueError("Invalid detection settings: check sigma, threshold, area, ROI and bounds.")
    calibration = data.get("calibration")
    if not allow_stale and mode == "calibrated" and calibrated is not None and calibration is not None:
        if not isinstance(calibration, dict):
            raise ValueError("Invalid calibration metadata; recalibrate the background.")
        if calibration.get("separation_seconds") is not None:
            raise ValueError("Old two-frame calibration; recalibrate the background.")
        for key in ("gaussian_sigma", "roi_enabled", "roi_ymin", "roi_ymax"):
            if calibration.get(key) != data[key]:
                raise ValueError(f"Detection setting {key} changed; recalibrate the background.")
    return data


def save_calibration(threshold, path=SETTINGS_PATH, **metadata):
    """Persist the calibrated Igor threshold without partially writing the JSON."""
    if (isinstance(threshold, bool) or not isinstance(threshold, (int, float))
            or not math.isfinite(threshold) or threshold <= 0):
        raise ValueError("Calibrated threshold must be positive and finite.")
    path = Path(path)
    data = load_settings(path, allow_stale=True)
    data["threshold_mode"] = "calibrated"
    data["calibrated_threshold"] = float(threshold)
    data["calibration"] = metadata
    temporary = None
    try:
        with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent,
                                         prefix=path.name + ".", suffix=".tmp",
                                         delete=False) as output:
            temporary = Path(output.name)
            json.dump(data, output, indent=2, allow_nan=False)
            output.write("\n")
        os.replace(temporary, path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
