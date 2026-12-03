"""Offline checks for signed blank-frame calibration and fixed Igor thresholds."""

import json
from pathlib import Path
import tempfile
import unittest

import numpy as np

from config.detection_config import load_settings
from streak_detection import detect_with_settings
from trap_bridge import analyze_array, calibrate_array, detect_array


SETTINGS = {
    "gaussian_sigma": 0,
    "threshold_multiplier": 1.5,
    "threshold_mode": "calibrated",
    "calibrated_threshold": None,
    "minimum_area_px": 4,
    "roi_enabled": True,
    "roi_ymin": 2,
    "roi_ymax": 10,
}


class BackgroundCalibrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name) / "detection_settings.json"
        self.path.write_text(json.dumps(SETTINGS), encoding="utf-8")

    def test_blank_difference_is_signed_and_saved_with_metadata(self):
        first = np.full((32, 12), 100, dtype=np.uint16)
        second = first.copy()
        second[5, 5] = 105
        second[6, 5] = 50  # Negative residual must not wrap as a uint16.
        second[7, 0] = 1000  # Outside the ROI; should not set the threshold.
        threshold = calibrate_array(first, second, settings_path=self.path)
        self.assertAlmostEqual(threshold, 6.5)
        settings = load_settings(self.path)
        self.assertEqual(settings["threshold_mode"], "calibrated")
        self.assertEqual(settings["calibrated_threshold"], threshold)
        self.assertEqual(settings["calibration"]["noise_peak"], 5)
        self.assertEqual(settings["calibration"]["image_size_xy"], [32, 12])

        blank = np.zeros(first.shape, dtype=np.float64)
        blank[5, 5] = 5
        self.assertEqual(detect_array(blank, settings)[1][0], 0)
        particle = blank.copy()
        particle[12:16, 4:8] = 20
        table, stats = detect_array(particle, settings)
        self.assertEqual(table.shape[0], 1)
        self.assertEqual(stats[1], threshold)

    def test_threshold_does_not_change_with_particle_count(self):
        first = np.zeros((32, 12), dtype=np.uint16)
        second = first.copy()
        second[1, 4] = 2
        threshold = calibrate_array(first, second, settings_path=self.path)
        settings = load_settings(self.path)
        one = np.zeros(first.shape, dtype=np.float64)
        one[2:6, 3:7] = 20
        two = one.copy()
        two[20:24, 3:7] = 20
        self.assertEqual(detect_array(one, settings)[1][0], 1)
        self.assertEqual(detect_array(two, settings)[1][0], 2)
        self.assertEqual(detect_array(one, settings)[1][1], threshold)
        self.assertEqual(detect_array(two, settings)[1][1], threshold)
        self.assertEqual(analyze_array(one, detection_settings=settings)[1][6], threshold)
        self.assertEqual(analyze_array(two, detection_settings=settings)[1][6], threshold)

    def test_missing_or_stale_calibration_fails_closed(self):
        with self.assertRaisesRegex(ValueError, "not calibrated"):
            detect_with_settings(np.zeros((12, 32)), load_settings(self.path))
        first = np.zeros((32, 12), dtype=np.uint16)
        calibrate_array(first, first, settings_path=self.path)
        changed = json.loads(self.path.read_text(encoding="utf-8"))
        changed["gaussian_sigma"] = 3
        self.path.write_text(json.dumps(changed), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "recalibrate"):
            load_settings(self.path)

    def test_mismatched_calibration_frames_do_not_write_settings(self):
        before = self.path.read_text(encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "equally sized"):
            calibrate_array(np.zeros((10, 12)), np.zeros((11, 12)),
                            settings_path=self.path)
        self.assertEqual(self.path.read_text(encoding="utf-8"), before)


if __name__ == "__main__":
    unittest.main()
