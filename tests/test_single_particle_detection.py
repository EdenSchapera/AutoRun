"""Offline tests for the detection-only Igor bridge and counting policy."""

import unittest
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np

from streak_detection import detect_with_settings
from trap_bridge import COLUMNS, analyze_array, detect_array, detect_wave
from track_streaks import load_tracking_settings
from detect_and_track import DEFAULT_TRACKING_SETTINGS


SETTINGS = {
    "gaussian_sigma": 0,
    "threshold_multiplier": 2,
    "minimum_area_px": 5,
    "roi_enabled": True,
    "roi_ymin": 8,
    "roi_ymax": 24,
}


def image(left=True, right=True, speck=False):
    pixels = np.zeros((140, 32), dtype=np.uint16)  # Igor [x, y]
    if left:
        pixels[3:7, 10:16] = 200
    if right:
        pixels[97:101, 11:17] = 200
    if speck:
        pixels[50, 15] = 200
    return pixels


class DetectionOnlyTests(unittest.TestCase):
    def test_distant_second_particle_keeps_separate_track_from_original_target(self):
        tracking = load_tracking_settings(DEFAULT_TRACKING_SETTINGS)

        def frame(noise_x=None):
            pixels = np.zeros((350, 50), dtype=np.uint16)
            pixels[25:30, 12:19] = 200
            if noise_x is not None:
                pixels[noise_x:noise_x + 5, 12:19] = 200
            return pixels

        single, first_meta = analyze_array(frame(), detection_settings=SETTINGS,
                                           tracking_settings=tracking)
        target_id = int(first_meta[1])
        self.assertEqual(first_meta[2], 1)
        two, second_meta = analyze_array(frame(235), single, int(first_meta[5]), target_id,
                                         detection_settings=SETTINGS, tracking_settings=tracking)
        self.assertEqual((second_meta[0], second_meta[1], second_meta[2]), (2, target_id, 1))
        noise_id = int(next(row[1] for row in two if row[1] != target_id))
        self.assertEqual(next(row[10] for row in two if row[1] == noise_id), 0)
        tracked, last_meta = analyze_array(frame(235), two, int(second_meta[5]), target_id,
                                           detection_settings=SETTINGS, tracking_settings=tracking)
        self.assertEqual(last_meta[2], 1)
        self.assertEqual(next(row[10] for row in tracked if row[1] == noise_id), 1)
        self.assertEqual(abs(tracked[0, 6] - tracked[1, 6]), 210)

    def test_count_and_boxes_without_assigning_targets(self):
        for left, right, count in ((False, False, 0), (True, False, 1), (True, True, 2)):
            with self.subTest(count=count):
                table, stats = detect_array(image(left, right), SETTINGS)
                self.assertEqual(table.shape, (count, len(COLUMNS)))
                self.assertEqual(stats[0], count)
                self.assertEqual(stats[2:].tolist(), [1, 8, 24])
                self.assertTrue(np.all(table[:, 1] == 0))
        self.assertEqual(detect_array(image(), SETTINGS)[0][0, 2:6].tolist(),
                         [3, 10, 6, 15])

    def test_minimum_area_does_not_count_specks(self):
        table, stats = detect_array(image(left=True, right=False, speck=True), SETTINGS)
        self.assertEqual(stats[0], 1)
        self.assertEqual(table.shape[0], 1)
        _, detections, _ = detect_with_settings(image(speck=True).T, SETTINGS)
        self.assertEqual(len(detections), 2)

    def test_named_igor_wave_without_tracker_state(self):
        class Wave:
            def __init__(self, name):
                self.name = name

            def asarray(self):
                self.assert_name()
                return image(left=False, right=True)

            def assert_name(self):
                if self.name != "root:myImageWave":
                    raise ValueError(self.name)

        with (patch.dict("sys.modules", igorpro=SimpleNamespace(wave=Wave)),
              patch("trap_bridge.load_settings", return_value={
                  **SETTINGS, "threshold_mode": "calibrated",
                  "calibrated_threshold": 10,
              })):
            table, stats = detect_wave("root:myImageWave")
        self.assertEqual(table.shape[0], 1)
        self.assertEqual(stats[0], 1)

    def test_igor_wave_rejects_uncalibrated_or_adaptive_settings(self):
        camera = SimpleNamespace(wave=lambda _: SimpleNamespace(asarray=lambda: image()))
        with (patch.dict("sys.modules", igorpro=camera),
              patch("trap_bridge.load_settings", return_value=SETTINGS)):
            with self.assertRaisesRegex(ValueError, "calibrated fixed"):
                detect_wave("root:myImageWave")

    def test_invalid_image(self):
        with self.assertRaises(ValueError):
            detect_array(np.zeros((3, 4, 2)), SETTINGS)

    def test_signed_background_subtracted_image_is_detectable(self):
        # A post-load frame minus its background can contain negative pixels.
        difference = image(left=True, right=False).astype(np.float64) - 50
        self.assertLess(difference.min(), 0)
        table, stats = detect_array(difference, SETTINGS)
        self.assertEqual(stats[0], 1)
        self.assertEqual(table[0, 2:6].tolist(), [3, 10, 6, 15])


if __name__ == "__main__":
    unittest.main()
