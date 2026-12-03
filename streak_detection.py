"""Detect streaks in TIFF images or a ZIP archive using detection_settings.json."""

import argparse
import io
import json
import math
from pathlib import Path
import zipfile

import numpy as np
from PIL import Image
from scipy import ndimage

from config.detection_config import SETTINGS_PATH, load_settings


def roi_bounds(height, bottom_extension=250, ymin=None, ymax=None):
    """Return the inclusive start and exclusive end of the vertical ROI."""
    if ymin is not None and ymax is not None:
        return min(height, ymin), min(height, ymax)
    return height // 3, min(height, 2 * height // 3 + bottom_extension)


def voltage_from_name(name):
    try:
        value = float(Path(name).stem)
        return value if math.isfinite(value) else None
    except ValueError:
        return None


def image_names(archive):
    names = [n for n in archive.namelist()
             if not n.endswith("/") and Path(n).suffix.lower() in (".tif", ".tiff")]
    return sorted(names, key=lambda n: (voltage_from_name(n) is None,
                                        voltage_from_name(n) or 0, n))


def _prepare_image(image, sigma, center_roi, roi_bottom_extension, roi_ymin, roi_ymax):
    """Apply the identical blur and ROI to calibration and detection frames."""
    pixels = np.asarray(image)
    if pixels.ndim == 3:
        if not isinstance(image, Image.Image):
            raise ValueError("Color arrays are not supported; supply a grayscale image.")
        pixels = np.asarray(image.convert("L"))
    if pixels.ndim != 2 or not np.issubdtype(pixels.dtype, np.number):
        raise ValueError("Expected a 2D numeric grayscale image.")
    if not np.isfinite(pixels).all():
        raise ValueError("Image contains non-finite pixels.")
    pixels = pixels.astype(np.float64)

    # Smooth the full image to avoid artificial ROI edge effects.
    blurred = (
        ndimage.gaussian_filter(pixels, sigma=sigma)
        if sigma else pixels
    )

    # Construct the detection ROI.
    roi_mask = np.ones(pixels.shape, dtype=bool)

    if center_roi:
        lo, hi = roi_bounds(
            pixels.shape[0],
            roi_bottom_extension,
            roi_ymin,
            roi_ymax
        )

        if hi <= lo:
            raise ValueError("ROI is empty or outside the image.")

        roi_mask[:] = False
        roi_mask[lo:hi, :] = True

    return blurred, roi_mask


def detect(image, sigma, threshold_sigma, minimum_area, center_roi=False,
             roi_bottom_extension=250, roi_ymin=None, roi_ymax=None,
             fixed_threshold=None):
    """Detect regions in a grayscale [y, x] image with a fixed or adaptive threshold."""
    blurred, roi_mask = _prepare_image(
        image, sigma, center_roi, roi_bottom_extension, roi_ymin, roi_ymax)

    # A calibrated Igor run never adjusts its threshold to the particle count.
    roi_pixels = blurred[roi_mask]
    if fixed_threshold is None:
        threshold = float(roi_pixels.mean() + threshold_sigma * roi_pixels.std())
    else:
        if not math.isfinite(fixed_threshold) or fixed_threshold <= 0:
            raise ValueError("A positive finite calibrated threshold is required.")
        threshold = float(fixed_threshold)

    # Detect only inside the ROI.
    binary = (blurred > threshold) & roi_mask

    labels, _ = ndimage.label(
        binary,
        structure=np.ones((3, 3))
    )

    sizes = np.bincount(labels.ravel())
    keep = sizes >= minimum_area
    keep[0] = False

    regions = {}
    for label, bounds in enumerate(ndimage.find_objects(labels), 1):
        if bounds is None or not keep[label]:
            continue
        ys, xs = bounds
        y0, y1, x0, x1 = ys.start, ys.stop - 1, xs.start, xs.stop - 1
        ys_local, xs_local = np.nonzero(labels[ys, xs] == label)
        regions[label] = {
            "label": label,
            "bbox_xyxy": [x0, y0, x1, y1],
            "centroid_xy": [float(xs_local.mean() + x0), float(ys_local.mean() + y0)],
            "area_px": int(len(xs_local)),
            "bbox_diagonal_px": math.hypot(x1 - x0, y1 - y0),
        }
    return labels, regions, threshold


def detect_with_settings(image, settings):
    mode = settings.get("threshold_mode", "adaptive")
    if mode not in ("adaptive", "calibrated"):
        raise ValueError(f"Unknown threshold mode: {mode}")
    threshold = None
    if mode == "calibrated":
        threshold = settings.get("calibrated_threshold")
        if threshold is None:
            raise ValueError("Background threshold not calibrated; calibrate an empty trap first.")
    return detect(image, settings["gaussian_sigma"], settings["threshold_multiplier"],
                   settings["minimum_area_px"], settings["roi_enabled"],
                   roi_ymin=settings["roi_ymin"], roi_ymax=settings["roi_ymax"],
                   fixed_threshold=threshold)


def calibrate_empty_difference(difference_yx, settings):
    """Choose a conservative fixed threshold above every blurred blank-pair pixel."""
    blurred, roi_mask = _prepare_image(
        difference_yx, settings["gaussian_sigma"], settings["roi_enabled"],
        250, settings["roi_ymin"], settings["roi_ymax"])
    noise_peak = float(blurred[roi_mask].max())
    # The mean of signed differences can approach zero even when shifted edges
    # produce bright blobs. This margin is a starting point, not a noise guarantee.
    return max(1.0, 1.1 * max(noise_peak, 0) + 1.0), noise_peak


def detect_image(image, settings_path=None):
    """Detect regions in one Pillow image using the JSON detection settings."""
    settings = load_settings(settings_path) if settings_path is not None else load_settings()
    _, regions, _ = detect_with_settings(image, settings)
    return list(regions.values())


def analyze_image(image, name, settings):
    labels, regions, threshold = detect_with_settings(image, settings)
    return {"filename": name, "voltage_V": voltage_from_name(name),
            "image_size_xy": [int(labels.shape[1]), int(labels.shape[0])],
            "threshold_value": threshold, "regions": list(regions.values())}


def analyze_path(path, settings):
    path = Path(path)
    if zipfile.is_zipfile(path):
        with zipfile.ZipFile(path) as archive:
            names = image_names(archive)
            if not names:
                raise ValueError("ZIP contains no TIFF images.")
            frames = []
            for name in names:
                with archive.open(name) as f:
                    image = Image.open(io.BytesIO(f.read()))
                    image.load()
                frames.append(analyze_image(image, name, settings))
    else:
        with Image.open(path) as image:
            image.load()
            frames = [analyze_image(image, path.name, settings)]
    return {"format_version": 1, "source": str(path), "settings": settings,
            "coordinate_convention": "x,y pixels; bbox extrema inclusive; ROI ymax exclusive",
            "frames": frames}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="TIFF image or ZIP containing TIFF images")
    parser.add_argument("--settings", default=str(SETTINGS_PATH))
    parser.add_argument("--output", "-o", help="Write JSON to this file instead of standard output")
    args = parser.parse_args()
    try:
        result = analyze_path(args.input, load_settings(args.settings))
        text = json.dumps(result, indent=2, allow_nan=False)
        if args.output:
            Path(args.output).write_text(text + "\n", encoding="utf-8")
        else:
            print(text)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as exc:
        parser.exit(1, f"Detection failed: {exc}\n")


if __name__ == "__main__":
    main()
