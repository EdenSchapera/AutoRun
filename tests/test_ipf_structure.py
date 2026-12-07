"""Offline checks for the three Igor procedure-file responsibilities."""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
FILES = ("ExperimentControl.ipf", "ImageProcessing.ipf", "Display.ipf")


class ProcedureStructureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sources = {name: (ROOT / name).read_text(encoding="utf-8")
                       for name in FILES}

    def test_retired_procedures_are_not_loaded_from_disk(self):
        self.assertFalse((ROOT / "TrapPythonWorkflow.ipf").exists())
        self.assertFalse((ROOT / "TrapSingleParticleWorkflow.ipf").exists())

    def test_functions_are_defined_once_and_interface_calls_resolve(self):
        definitions = {}
        for filename, source in self.sources.items():
            for name in re.findall(r"^Function\s+(\w+)\s*\(", source, re.MULTILINE):
                self.assertNotIn(name, definitions, f"{name} also in {definitions.get(name)}")
                definitions[name] = filename
        for filename, source in self.sources.items():
            for name in re.findall(r"\b((?:ExC|TrapImage|TrapDisplay)_\w+)\s*\(", source):
                self.assertIn(name, definitions, f"{filename} calls undefined {name}")
        control_functions = [name for name, filename in definitions.items()
                             if filename == "ExperimentControl.ipf"]
        self.assertTrue(all(name.startswith("ExC_") for name in control_functions))
        self.assertEqual(definitions["ExC_RunCycles"], "ExperimentControl.ipf")
        self.assertEqual(definitions["TrapImage_AnalyzeTracked"], "ImageProcessing.ipf")
        self.assertEqual(definitions["TrapDisplay_UpdateView"], "Display.ipf")
        self.assertNotIn("Trap_RunCycles", definitions)
        self.assertNotIn("TrapSingle_RunCycles", definitions)

    def test_python_and_window_commands_stay_in_their_layers(self):
        control = self.sources["ExperimentControl.ipf"]
        processing = self.sources["ImageProcessing.ipf"]
        display = self.sources["Display.ipf"]
        self.assertNotRegex(control, r"(?m)^\s*Python(?:Env|/)")
        self.assertNotRegex(control, r"(?m)^\s*(?:NewImage|Display/|AppendToGraph|ModifyGraph|DoWindow|DoUpdate)\b")
        self.assertNotRegex(processing, r"(?m)^\s*(?:NewImage|Display/|AppendToGraph|ModifyGraph|DoWindow|DoUpdate|takeone|loadSideCam|loadTopCam|SetC1Frequency|setV2)\b")
        self.assertNotRegex(display, r"(?m)^\s*(?:Python(?:Env|/)|takeone|loadSideCam|loadTopCam|SetC1Frequency|setV2)\b")

    def test_background_is_captured_before_loading_and_subtracted_before_detection(self):
        control = self.sources["ExperimentControl.ipf"]
        load = control.split("Function ExC_LoadUntilDetected()", 1)[1].split("\nEnd", 1)[0]
        capture = control.split("Function ExC_Capture(mode)", 1)[1].split("\nEnd", 1)[0]
        self.assertLess(load.index("backgroundReady = 0"), load.index("ExC_RefreshBackground()"))
        self.assertLess(load.index("ExC_RefreshBackground()"), load.index("loadPart(); AbortOnRTE"))
        first_background = load.index("ExC_RefreshBackground()")
        retry_background = load.index("ExC_RefreshBackground()", first_background + 1)
        self.assertEqual(load.count("ExC_RefreshBackground()"), 2)
        self.assertLess(load.index("if (minCount >= 1)"), retry_background)
        self.assertLess(retry_background, load.index("loadPart(); AbortOnRTE"))
        self.assertIn("for (i = 0; i < 3; i += 1)", load)
        self.assertIn("ExC_LiveSleep(1)", load)
        self.assertIn("if (attempts >= 10)", load)
        self.assertNotIn("if (i == 3)", load)
        self.assertLess(capture.index("TrapImage_SubtractBackground()"),
                        capture.index("TrapImage_Detect()"))
        self.assertLess(capture.index("TrapImage_SubtractBackground()"),
                        capture.index("TrapImage_AnalyzeTracked()"))

    def test_processing_tracking_and_top_display_share_signed_subtracted_wave(self):
        processing = self.sources["ImageProcessing.ipf"]
        display = self.sources["Display.ipf"]
        difference = "root:TrapSingle:subtractedTopImage"
        self.assertIn("Make/O/D/N=(1,1) " + difference, processing)
        self.assertIn("difference = image[p][q] - background[p][q]", processing)
        self.assertIn("DimSize(image, 0) != DimSize(background, 0)", processing)
        self.assertIn("DimSize(image, 1) != DimSize(background, 1)", processing)
        self.assertIn(f"trap_bridge.detect_wave('{difference}')", processing)
        self.assertIn(f"trap_bridge.analyze_wave('{difference}'", processing)
        self.assertIn("Wave/Z top = " + difference, processing)
        self.assertIn("if (!topImageReady || !WaveExists(top)", processing)
        self.assertIn("Wave/Z image = " + difference, display)
        self.assertIn("Wave/Z side = root:myImageWave", processing)

    def test_workflow_order_warns_without_blocking_commands(self):
        control = self.sources["ExperimentControl.ipf"]

        def body(name):
            return control.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        expected_phase = {
            "ExC_CaptureTracked": "SINGLE_READY;BALANCED",
            "ExC_IsolateUntilOne": "LOADED",
            "ExC_MeasureAt": "SINGLE_READY;BALANCING;BALANCED",
            "ExC_BalanceUntilMinimum": "SINGLE_READY;BALANCED",
            "ExC_SaveSideImage": "BALANCED",
            "ExC_DumpExplicit": "IMAGE_SAVED",
        }
        for name, phases in expected_phase.items():
            with self.subTest(command=name):
                self.assertIn(f'ExC_WarnPhase("{name}", "{phases}")', body(name))
                self.assertNotIn("CmpStr(phase,", body(name))
        for name in ("ExC_CaptureTracked", "ExC_ConfirmSingleton",
                     "ExC_MeasureAt", "ExC_BalanceUntilMinimum"):
            self.assertIn(f'ExC_WarnFrequency("{name}")', body(name))
        self.assertIn("WARNING:", body("ExC_WarnPhase"))
        self.assertIn("continuing.", body("ExC_WarnFrequency"))
        self.assertNotIn("return ExC_Fail(\"Top camera not prepared", body("ExC_Capture"))
        self.assertNotIn("return ExC_Fail(\"Load particles", body("ExC_TestFrequency"))
        self.assertIn("continuing with side-camera capture", body("ExC_SaveSideImage"))

    def test_live_monitor_pauses_for_analysis_snaps_and_resumes_after_side_camera(self):
        control = self.sources["ExperimentControl.ipf"]
        processing = self.sources["ImageProcessing.ipf"]
        display = self.sources["Display.ipf"]

        def body(name, source=control):
            return source.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        self.assertIn("requested = 1", body("ExC_StartLiveMonitor"))
        self.assertIn("requested = 0", body("ExC_StopLiveMonitor"))
        self.assertIn("streamStart(); AbortOnRTE", body("ExC_ResumeLive"))
        self.assertIn("streamStop(); AbortOnRTE", body("ExC_SuspendLiveForSnap"))
        self.assertIn("TrapDisplay_PauseLive()", body("ExC_SuspendLiveForSnap"))
        self.assertNotIn("TrapDisplay_StopLive()", body("ExC_SuspendLiveForSnap"))
        self.assertNotIn("requested = 0", body("ExC_PauseLive"))
        self.assertIn("return ExC_SuspendLiveForSnap()", body("ExC_PauseLive"))
        self.assertNotIn("TrapDisplay_StopLive()", body("ExC_PauseLive"))
        self.assertNotIn("TrapDisplay_CloseLiveWindows()", body("ExC_PauseLive"))
        self.assertIn("TrapDisplay_StopLive()", body("ExC_StopLiveMonitor"))
        prepare = body("ExC_PrepareTop")
        self.assertLess(prepare.index("topReady = 0"), prepare.index("loadTopCam(); AbortOnRTE"))
        self.assertLess(prepare.index("MMC_SetExposure 15; AbortOnRTE"), prepare.index("topReady = 1"))
        self.assertLess(prepare.index("topReady = 1"), prepare.index("ExC_ResumeLive()"))
        self.assertLess(body("ExC_SaveSideImage").index("ExC_PauseLive()"),
                        body("ExC_SaveSideImage").index("loadSideCam(); AbortOnRTE"))
        capture = body("ExC_CaptureRawTop")
        self.assertLess(capture.index("ExC_SuspendLiveForSnap()"),
                        capture.index("takeone(); AbortOnRTE"))
        self.assertLess(capture.index("takeone(); AbortOnRTE"), capture.index("ExC_ResumeLive()"))
        self.assertIn("if (snapFailed)", capture)
        self.assertNotIn("root:mySequenceWave", capture)
        self.assertNotIn("WaveModCount(", control)
        self.assertNotIn("TrapImage_CopyLiveFrame", processing)
        self.assertIn("TrapDisplay_CloseLiveWindows()", body("ExC_StopLiveMonitor")
                      + body("ExC_PauseLive") + body("TrapDisplay_StopLive", display))
        self.assertIn("rawPreview = sequence[p][q]", display)
        self.assertIn("difference = sequence[p][q] - background[p][q]", display)
        self.assertIn("difference = NaN", display)
        self.assertIn("NewImage/N=TrapSingleLive root:TrapSingle:liveRawPreview", display)
        self.assertIn("NewImage/N=TrapSingleLiveSubtracted root:TrapSingle:livePreview", display)
        self.assertIn("CtrlNamedBackground TrapSingleLiveTask, start", display)
        start_live = body("TrapDisplay_StartLive", display)
        self.assertEqual(start_live.count("if (!V_flag)"), 2)
        self.assertNotIn("DoWindow/F", start_live)
        self.assertIn("TrapDisplay_DrawLive()", body("ExC_LiveSleep"))
        self.assertIn("ExC_LiveSleep(5)", body("ExC_LoadUntilDetected"))

    def test_init_prepares_top_and_live_monitor_remains_opt_in(self):
        control = self.sources["ExperimentControl.ipf"]

        def body(name):
            return control.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        init = body("ExC_Init")
        self.assertLess(init.index("TrapImage_Init(projectFolder)"),
                        init.index("ExC_PrepareTop()"))
        self.assertLess(init.index("ExC_PrepareTop()"), init.index("initialized = 1"))
        self.assertLess(init.index("ExC_DumpAndRestore(2)"),
                        init.index("ExC_CalibrateBackground()"))
        self.assertLess(init.index("ExC_CalibrateBackground()"), init.index("initialized = 1"))
        self.assertIn("root:TrapSingle:liveRequested = 0", init)
        self.assertNotIn("resumeLive", init)
        self.assertNotIn("ExC_StartLiveMonitor()", init)

        load = body("ExC_LoadUntilDetected")
        self.assertIn("if (!topReady)", load)
        self.assertLess(load.index("if (!topReady)"), load.index("ExC_StartRun()"))
        self.assertNotIn("if (ExC_PrepareTop()", load)

        cycles = body("ExC_RunCycles")
        self.assertIn("if (!ExC_Ready())", cycles)
        self.assertNotIn("ExC_Init(", cycles)
        self.assertNotIn("ExC_PrepareTop()", cycles)
        self.assertIn("dumpSeconds = 2", cycles)
        self.assertIn("Function ExC_RunCycles(startV, cycleLimit, minFreq, freqStep, [dumpSeconds, forceCycle])",
                      control)
        explicit = body("ExC_DumpExplicit")
        self.assertIn("dumpSeconds = 2", explicit)
        self.assertLess(explicit.index("ExC_DumpAndRestore(dumpSeconds)"),
                        explicit.index("ExC_PrepareTop()"))
        self.assertLess(explicit.index("ExC_PrepareTop()"),
                        explicit.index("ExC_CalibrateBackground()"))

    def test_forced_cycles_dump_reset_and_retry_only_after_successful_recovery(self):
        control = self.sources["ExperimentControl.ipf"]

        def body(name):
            return control.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        cycles = body("ExC_RunCycles")
        recovery = body("ExC_RecoverFailedCycle")
        self.assertIn("if (ParamIsDefault(forceCycle))", cycles)
        self.assertIn("forceCycle = 0", cycles)
        self.assertIn("startedLoading = topReady", cycles)
        for stage in ("ExC_SetVoltageChecked(startV)", "ExC_LoadUntilDetected()",
                      "ExC_IsolateUntilOne(minFreq, freqStep)",
                      "ExC_BalanceUntilMinimum(startV)", "ExC_SaveSideImage(cycle)",
                      "ExC_DumpExplicit(dumpSeconds=dumpSeconds)"):
            self.assertIn(stage, cycles)
        self.assertIn("if (!forceCycle || ExC_RecoverFailedCycle(dumpSeconds, startedLoading) < 0)",
                      cycles)
        self.assertLess(cycles.index("ExC_RecoverFailedCycle("),
                        cycles.index("continue"))
        self.assertLess(cycles.index("continue"), cycles.index("i += 1"))
        self.assertLess(recovery.index("ExC_DumpAndRestore(dumpSeconds)"),
                        recovery.index("ExC_ResetRun()"))
        self.assertLess(recovery.index("ExC_ResetRun()"),
                        recovery.index("ExC_PrepareTop()"))
        self.assertLess(recovery.index("ExC_PrepareTop()"),
                        recovery.index("ExC_CalibrateBackground()"))
        self.assertIn("if (startedLoading)", recovery)
        self.assertIn("ExC_ResetState()", recovery)
        self.assertIn("return -1", recovery)

    def test_balance_stops_at_quarter_volt_step(self):
        control = self.sources["ExperimentControl.ipf"]
        balance = control.split("Function ExC_BalanceUntilMinimum(", 1)[1].split("\nEnd", 1)[0]
        self.assertIn("for (i = 0; i < 80 && step > 0.25; i += 1)", balance)
        self.assertIn("if (step > 0.25)", balance)
        self.assertNotIn("step > 0.01", balance)

    def test_balance_recovers_and_tracks_distant_noise_with_safety_dump(self):
        control = self.sources["ExperimentControl.ipf"]
        display = self.sources["Display.ipf"]

        def body(name, source=control):
            return source.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        capture = body("ExC_Capture")
        self.assertIn("if (mode == 2 && count == -3)", capture)
        self.assertIn("if (meta[0] >= 2)", capture)
        self.assertIn('ExC_Fail("Tracked target match is new or ambiguous.")', capture)
        rollback = body("ExC_RecoverBalance")
        self.assertLess(rollback.index("ExC_SetVoltageChecked(rollbackV)"),
                        rollback.index("ExC_LiveSleep(2)"))
        self.assertLess(rollback.index("ExC_LiveSleep(2)"), rollback.index("ExC_Capture(2)"))
        self.assertIn("ExC_ValidateBalancePair(0, baseline, 0)", rollback)
        self.assertIn("ExC_ValidateBalancePair(candidate, baseline, 1)", rollback)
        self.assertIn("twoParticles = 1", rollback)
        pair = body("ExC_ValidateBalancePair")
        self.assertIn("abs(regions[targetRow][6] - regions[noiseRow][6]) <= 150", pair)
        self.assertIn("abs(meta[3] - historicDiagonal) > 0.1 * historicDiagonal", pair)
        self.assertIn("regions[noiseRow][1] != expectedNoiseID", pair)
        self.assertIn("return ExC_DumpCloseNoise()", pair)
        self.assertIn("ExC_DumpAndRestore(2)", body("ExC_DumpCloseNoise"))
        self.assertIn("ExC_CheckBalanceFrame(count, actual)", body("ExC_MeasureAt"))
        self.assertIn("total += meta[3]", body("ExC_MeasureAt"))
        self.assertIn("ExC_CheckBalanceFrame(finalCount, bestV)", body("ExC_BalanceUntilMinimum"))
        self.assertIn("previousMeta[0] == 1 && previousMeta[2] == 1",
                      body("ExC_BalanceUntilMinimum"))
        cycles = body("ExC_RunCycles")
        self.assertIn("logWave[row][8] = twoParticles", cycles)
        self.assertLess(cycles.index("logWave[row][5] = 1"),
                        cycles.index("logWave[row][8] = twoParticles"))
        self.assertIn("if (!balanceDumped)", body("ExC_RecoverFailedCycle"))
        view = body("TrapDisplay_UpdateView", display)
        self.assertIn("regions[i][1] == noiseID", view)
        self.assertIn("killX = {meta[7]-150, meta[7]-150, NaN, meta[7]+150", view)
        self.assertIn("rgb(grayY)=(30000,30000,30000)", view)
        self.assertIn("AppendToGraph/W=TrapSingleView/T=top killY vs killX", view)

    def test_calibration_average_do_not_claim_a_run_and_failed_loads_dump_before_background(self):
        control = self.sources["ExperimentControl.ipf"]
        processing = self.sources["ImageProcessing.ipf"]

        def body(name, source=control):
            return source.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        calibration = body("ExC_CalibrateBackground")
        self.assertIn("Function ExC_CalibrateBackground([calibrationSeconds])", control)
        self.assertIn("ParamIsDefault(calibrationSeconds)", calibration)
        self.assertIn("calibrationSeconds = 5", calibration)
        self.assertIn("calibrationSeconds <= 0", calibration)
        self.assertIn("return ExC_CollectBackground(calibrationSeconds, 1)", calibration)
        collect = body("ExC_CollectBackground")
        self.assertLess(collect.index("ExC_SuspendLiveForSnap()"),
                        collect.index("takeone(); AbortOnRTE"))
        self.assertLess(collect.index("TrapImage_AddBackgroundFrame()"),
                        collect.index("TrapImage_FinishBackgroundCollection("))
        self.assertLess(collect.index("TrapImage_CancelBackgroundCollection()"),
                        collect.index("ExC_ResumeLive()"))
        self.assertIn("elapsed < seconds", collect)
        self.assertIn("count < 2", collect)
        self.assertNotIn("ExC_BeginRunIfIdle()", collect)
        self.assertNotIn("ExC_BeginRunIfIdle()", body("ExC_CaptureRawTop"))
        self.assertIn("ExC_BeginRunIfIdle()", body("ExC_Capture"))
        self.assertIn("trap_bridge.begin_background_collection(",
                      body("TrapImage_BeginBackgroundCollection", processing))
        self.assertIn("trap_bridge.finish_background_collection(",
                      body("TrapImage_FinishBackgroundCollection", processing))
        self.assertIn("if (!calibrationReady)", body("TrapImage_Detect", processing))
        self.assertIn("if (!calibrationReady)", body("TrapImage_AnalyzeTracked", processing))
        load = body("ExC_LoadUntilDetected")
        self.assertLess(load.index("if (minCount >= 1)"), load.index("ExC_DumpAndRestore(2)"))
        self.assertLess(load.index("ExC_DumpAndRestore(2)"), load.rindex("ExC_RefreshBackground()"))
        self.assertLess(load.rindex("ExC_RefreshBackground()"),
                        load.index("loadPart(); AbortOnRTE"))

    def test_background_view_refreshes_and_failed_stream_start_releases_buffer(self):
        control = self.sources["ExperimentControl.ipf"]
        display = self.sources["Display.ipf"]

        def body(name, source):
            return source.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        load = body("ExC_LoadUntilDetected", control)
        self.assertIn("return ExC_CollectBackground(5, 0)", body("ExC_RefreshBackground", control))
        self.assertLess(body("ExC_CollectBackground", control).index("TrapImage_FinishBackgroundCollection("),
                        body("ExC_CollectBackground", control).index("TrapDisplay_RefreshBackground()"))
        self.assertIn("TrapDisplay_ShowBackground()", body("ExC_ShowBackground", control))
        self.assertIn("NewImage/N=TrapSingleBackground root:TrapSingle:backgroundPreview",
                      body("TrapDisplay_ShowBackground", display))
        self.assertIn("preview = background[p][q]",
                      body("TrapDisplay_RefreshBackground", display))
        self.assertIn("SetWaveLock 0, root:mySequenceWave",
                      body("ExC_ReleaseSequenceBuffer", control))
        self.assertIn("MMI_ReleaseSequenceWave", body("ExC_ReleaseSequenceBuffer", control))
        self.assertLess(body("ExC_ReleaseSequenceBuffer", control).index("MMI_ReleaseSequenceWave"),
                        body("ExC_ReleaseSequenceBuffer", control).index("SetWaveLock 0"))
        resume = body("ExC_ResumeLive", control)
        self.assertLess(resume.index("ExC_ReleaseSequenceBuffer()"), resume.index("streamStart(); AbortOnRTE"))
        self.assertGreater(resume.rindex("ExC_ReleaseSequenceBuffer()"), resume.index("streamStart(); AbortOnRTE"))
        self.assertIn("requested = 0", resume)
        self.assertIn("return ExC_ReleaseSequenceBuffer()", body("ExC_SuspendLiveForSnap", control))

    def test_calibration_peak_diagnostic_is_published_only_on_success(self):
        control = self.sources["ExperimentControl.ipf"]
        processing = self.sources["ImageProcessing.ipf"]
        display = self.sources["Display.ipf"]

        def body(name, source):
            return source.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        calibrate = body("ExC_CalibrateBackground", control)
        self.assertLess(calibrate.index("diagnosticReady = 0"),
                        calibrate.index("ExC_CollectBackground("))
        self.assertIn("TrapDisplay_ShowCalibrationPeak()",
                      body("ExC_ShowCalibrationPeak", control))
        finish = body("TrapImage_FinishBackgroundCollection", processing)
        self.assertLess(finish.index("trap_bridge.background_diagnostics()"),
                        finish.index("trap_bridge.save_background_threshold("))
        self.assertLess(finish.index("trap_bridge.save_background_threshold("),
                        finish.index("diagnosticReady = 1"))
        self.assertIn("root:TrapSingle:calibrationPeakResidual", finish)
        self.assertIn("root:TrapSingle:calibrationPeakInfo", finish)
        show = body("TrapDisplay_ShowCalibrationPeak", display)
        self.assertIn("if (!diagnosticReady)", show)
        self.assertIn("root:TrapSingle:calibrationPeakPreview", show)
        self.assertIn("preview = peak[p][q]",
                      body("TrapDisplay_RefreshCalibrationPeak", display))

    def test_run_resets_use_explicit_ownership_and_leave_hardware_alone(self):
        control = self.sources["ExperimentControl.ipf"]
        processing = self.sources["ImageProcessing.ipf"]
        display = self.sources["Display.ipf"]

        def body(name, source=control):
            return source.split(f"Function {name}(", 1)[1].split("\nEnd", 1)[0]

        state = body("ExC_ResetState")
        self.assertIn('phase = "READY"', state)
        self.assertIn('failure = ""', state)
        self.assertNotIn("TrapImage_", state)
        self.assertNotIn("runLog", state)
        run = body("ExC_ResetRun")
        self.assertLess(run.index("row != lastRow"), run.index("Redimension/N=(lastRow,9) logWave"))
        self.assertIn("if (row >= 0)", run)
        self.assertIn("TrapImage_DeleteSideImage(index)", run)
        self.assertIn("ExC_ClearWorkingRun()", run)
        self.assertIn("sideImages = \"\"", run)
        self.assertIn("ExC_StartRun()", body("ExC_LoadUntilDetected"))
        self.assertIn("ExC_BeginRunIfIdle()", body("ExC_Capture"))
        self.assertIn("sideImages += num2istr(cycle)", body("ExC_SaveSideImage"))
        self.assertIn("currentRunLogRow = row", body("ExC_RunCycles"))
        self.assertIn("runActive = 0", body("ExC_RunCycles"))
        self.assertIn("runActive = 0", body("ExC_DumpExplicit"))
        experiment = body("ExC_ResetExperiment")
        self.assertIn("TrapImage_DeleteAllSideImages()", experiment)
        self.assertIn("Redimension/N=(0,9) logWave", experiment)
        self.assertIn("ExC_StopLiveMonitor()", experiment)
        for reset in (run, experiment):
            self.assertNotRegex(reset, r"\b(?:loadPart|setV2|SetC1Frequency|loadTopCam|loadSideCam)\s*\(")
        self.assertIn('WaveList("side_*", ";", "", folder)',
                      body("TrapImage_DeleteAllSideImages", processing))
        self.assertIn("root:TrapSingle:backgroundImage",
                      body("TrapImage_ClearWorkingImages", processing))
        self.assertIn("root:TrapSingle:lastTopImage",
                      body("TrapImage_ClearWorkingImages", processing))
        self.assertNotIn("KillWaves/Z root:myImageWave", processing)
        self.assertNotIn("KillWaves/Z root:mySequenceWave", processing)
        self.assertIn("TrapDisplay_RefreshBackground()", body("TrapDisplay_ClearRunViews", display))


if __name__ == "__main__":
    unittest.main()
