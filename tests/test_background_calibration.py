"""Offline checks for averaged empty-trap backgrounds and fixed Igor thresholds."""

import json
from pathlib import Path
import tempfile
import unittest

import numpy as np

from config.detection_config import load_settings
from streak_detection import detect_with_settings
from trap_bridge import BackgroundCollection, analyze_array, detect_array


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

    def calibrate(self, frames, duration=5, elapsed=5.1):
        collection = BackgroundCollection(settings_path=self.path)
        for frame in frames:
            collection.add(frame)
        background, result = collection.finish(duration, elapsed)
        collection.save_threshold(duration, elapsed)
        return background, result[0]

    def test_average_residuals_are_signed_and_saved_with_metadata(self):
        first = np.full((32, 12), 100, dtype=np.uint16)
        second = first.copy()
        second[5, 5] = 110
        second[6, 5] = 50  # Signed differences must not wrap as uint16.
        second[7, 0] = 1000  # Outside the ROI.
        background, threshold = self.calibrate([first, second])
        self.assertEqual(background.dtype, np.float64)
        self.assertEqual(background[5, 5], 105)
        self.assertEqual(background[6, 5], 75)
        self.assertAlmostEqual(threshold, 28.5)  # 25-unit residual at x=6.
        settings = load_settings(self.path)
        self.assertEqual(settings["threshold_mode"], "calibrated")
        self.assertEqual(settings["calibrated_threshold"], threshold)
        self.assertEqual(settings["calibration"]["noise_peak"], 25)
        self.assertEqual(settings["calibration"]["image_size_xy"], [32, 12])
        self.assertEqual(settings["calibration"]["duration_seconds"], 5)
        self.assertEqual(settings["calibration"]["elapsed_seconds"], 5.1)
        self.assertEqual(settings["calibration"]["frame_count"], 2)
        self.assertEqual(settings["calibration"]["peak_xy"], [6, 5])
        self.assertEqual(settings["calibration"]["peak_frame_index"], 1)
        self.assertNotIn("separation_seconds", settings["calibration"])

        blank = np.zeros(first.shape, dtype=np.float64)
        blank[6, 5] = 25
        self.assertEqual(detect_array(blank, settings)[1][0], 0)
        particle = blank.copy()
        particle[12:16, 4:8] = 40
        self.assertEqual(detect_array(particle, settings)[0].shape[0], 1)

    def test_peak_diagnostic_identifies_source_frame_and_roi_pixel(self):
        settings = dict(SETTINGS, gaussian_sigma=0)
        collection = BackgroundCollection(settings=settings, settings_path=self.path)
        frames = [np.full((32, 12), 100, dtype=np.uint16) for _ in range(3)]
        frames[0][4, 5] = 130
        frames[1][6, 5] = 10  # Negative excursion: the other frames reach +30.
        frames[2][7, 0] = 1000  # Ignore the bright pixel outside the ROI.
        for frame in frames:
            collection.add(frame)
        average, result = collection.finish(5, 5)
        residual, info = collection.diagnostics()
        self.assertEqual(average[6, 5], 70)
        np.testing.assert_array_equal(info, [6, 5, 1, 30])
        self.assertEqual(residual[6, 5], info[3])
        self.assertAlmostEqual(result[0], 1.1 * info[3] + 1)
        self.assertTrue(np.isnan(residual[7, 0]))
        collection.save_threshold(5, 5)
        metadata = load_settings(self.path)["calibration"]
        self.assertEqual(metadata["peak_xy"], [6, 5])
        self.assertEqual(metadata["peak_frame_index"], 1)

    def test_threshold_does_not_change_with_particle_count(self):
        first = np.zeros((32, 12), dtype=np.uint16)
        second = first.copy()
        second[1, 4] = 2
        _, threshold = self.calibrate([first, second])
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

    def test_refresh_averages_without_changing_saved_threshold(self):
        self.calibrate([np.zeros((8, 12)), np.ones((8, 12))])
        before = self.path.read_text(encoding="utf-8")
        collection = BackgroundCollection(calibrate=False)
        collection.add(np.full((8, 12), 4))
        collection.add(np.full((8, 12), 8))
        average, result = collection.finish(5, 5.2)
        np.testing.assert_array_equal(average, np.full((8, 12), 6))
        self.assertEqual(result[0], 0)
        with self.assertRaisesRegex(ValueError, "Finish calibration"):
            collection.diagnostics()
        self.assertEqual(self.path.read_text(encoding="utf-8"), before)

    def test_custom_duration_is_recorded(self):
        _, threshold = self.calibrate(
            [np.zeros((8, 12)), np.ones((8, 12))], duration=2.5, elapsed=2.7)
        metadata = load_settings(self.path)["calibration"]
        self.assertGreater(threshold, 0)
        self.assertEqual(metadata["duration_seconds"], 2.5)
        self.assertEqual(metadata["elapsed_seconds"], 2.7)
        self.assertEqual(metadata["frame_count"], 2)

    def test_missing_or_stale_calibration_fails_closed(self):
        with self.assertRaisesRegex(ValueError, "not calibrated"):
            detect_with_settings(np.zeros((12, 32)), load_settings(self.path))
        self.calibrate([np.zeros((32, 12)), np.zeros((32, 12))])
        changed = json.loads(self.path.read_text(encoding="utf-8"))
        changed["gaussian_sigma"] = 3
        self.path.write_text(json.dumps(changed), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "recalibrate"):
            load_settings(self.path)

    def test_legacy_two_frame_calibration_requires_recalibration(self):
        data = dict(SETTINGS, calibrated_threshold=4.0, calibration={"separation_seconds": 20})
        self.path.write_text(json.dumps(data), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "recalibrate"):
            load_settings(self.path)
        background, _ = self.calibrate([np.zeros((32, 12)), np.ones((32, 12))])
        self.assertEqual(background.shape, (32, 12))
        self.assertNotIn("separation_seconds", load_settings(self.path)["calibration"])

    def test_bad_frames_and_short_collection_do_not_write_settings(self):
        before = self.path.read_text(encoding="utf-8")
        collection = BackgroundCollection(settings_path=self.path)
        collection.add(np.zeros((10, 12)))
        with self.assertRaisesRegex(ValueError, "equally sized"):
            collection.add(np.zeros((11, 12)))
        with self.assertRaisesRegex(ValueError, "at least two frames"):
            collection.finish(5, 5)
        self.assertEqual(self.path.read_text(encoding="utf-8"), before)
        with self.assertRaisesRegex(ValueError, "finite"):
            collection.add(np.full((10, 12), np.nan))
        with self.assertRaisesRegex(ValueError, "positive duration"):
            collection.finish(0, 5)

    def test_blur_and_roi_use_same_processing_as_detection(self):
        settings = dict(SETTINGS, gaussian_sigma=1)
        collection = BackgroundCollection(settings=settings, settings_path=self.path)
        blank = np.full((16, 12), 100, dtype=np.uint16)
        changed = blank.copy()
        changed[6, 5] = 130
        collection.add(blank)
        collection.add(changed)
        background, result = collection.finish(5, 5)
        from streak_detection import _prepare_image
        blurred, mask = _prepare_image(
            (changed.astype(float) - background).T, 1, True, 250, 2, 10)
        self.assertAlmostEqual(collection.noise_peak, blurred[mask].max())
        self.assertAlmostEqual(result[0], 1.1 * collection.noise_peak + 1)
        residual, info = collection.diagnostics()
        self.assertAlmostEqual(residual[int(info[0]), int(info[1])], info[3])


if __name__ == "__main__":
    unittest.main()
