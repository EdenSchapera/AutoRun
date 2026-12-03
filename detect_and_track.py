"""Detect and track either two new images or one image after a tracked result."""

from pathlib import Path

from streak_detection import detect_image
from track_streaks import load_tracking_settings, track_regions

DEFAULT_TRACKING_SETTINGS = Path(__file__).parent / "config" / "tracking_settings.json"


def track_two_images(previous_image, current_image, *, detection_settings_path=None,
                     tracking_settings_path=DEFAULT_TRACKING_SETTINGS):
    """Detect two adjacent Pillow images and create a new tracking sequence.

    Initial IDs are arbitrary, and the first image has no match scores.
    Returns a result suitable for passing to ``track_next_image``.
    """
    settings = load_tracking_settings(tracking_settings_path)
    previous_detections = detect_image(previous_image, detection_settings_path)
    previous, next_id = track_regions([], previous_detections, settings, next_id=1)
    current_detections = detect_image(current_image, detection_settings_path)
    current, next_id = track_regions(previous["regions"], current_detections, settings, next_id)
    return {"previous": previous, "current": current, "next_id": next_id}


def track_next_image(previous_result, current_image, *, detection_settings_path=None,
                     tracking_settings_path=DEFAULT_TRACKING_SETTINGS):
    """Track one new Pillow image using the current frame of a prior result."""
    previous = previous_result["current"]
    next_id = previous_result["next_id"]
    settings = load_tracking_settings(tracking_settings_path)
    detections = detect_image(current_image, detection_settings_path)
    current, next_id = track_regions(previous["regions"], detections, settings, next_id)
    return {"previous": previous, "current": current, "next_id": next_id}
