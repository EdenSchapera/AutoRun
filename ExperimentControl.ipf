#pragma TextEncoding = "UTF-8"
#pragma rtGlobals=3

// Load alongside ImageProcessing.ipf and Display.ipf in ExperimentControl.pxp.
// Pre-isolation images are DETECTED, never tracked. SetC1Frequency() changes
// CHANNEL 1 ONLY. Balancing dumps if a noise particle enters its kill zone;
// all other manual dumps remain explicit.
// Workflow order is advisory; missing data and hardware failures remain errors.

Function ExC_Fail(reason)
    String reason
    if (DataFolderExists("root:TrapSingle"))
        SVAR phase = root:TrapSingle:phase
        SVAR failure = root:TrapSingle:failure
        phase = "MANUAL_REVIEW"
        failure = reason
    endif
    Printf "SINGLE-PARTICLE STOP for manual review: %s\r", reason
    return -1
End

Function ExC_Ready()
    if (!DataFolderExists("root:TrapSingle"))
        Print "Run ExC_Init(projectFolder) first."
        return 0
    endif
    NVAR/Z initialized = root:TrapSingle:initialized
    if (!NVAR_Exists(initialized) || initialized != 1)
        Print "ExC_Init(projectFolder) did not finish successfully."
        return 0
    endif
    return 1
End

// Track only the current run. Older logged rows are never inferred from phase.
Function ExC_StartRun()
    NVAR active = root:TrapSingle:runActive
    NVAR row = root:TrapSingle:currentRunLogRow
    SVAR sideImages = root:TrapSingle:currentRunSideImages
    active = 1
    row = -1
    sideImages = ""
    NVAR twoParticles = root:TrapSingle:balanceTwoParticles
    NVAR noiseID = root:TrapSingle:balanceNoiseID
    NVAR dumped = root:TrapSingle:balanceDumped
    twoParticles = 0
    noiseID = 0
    dumped = 0
    return 0
End

Function ExC_BeginRunIfIdle()
    NVAR active = root:TrapSingle:runActive
    if (!active)
        ExC_StartRun()
    endif
    return 0
End

// Stage-only reset. It deliberately does not touch camera or instrument state.
Function ExC_ResetState()
    if (!ExC_Ready())
        return -1
    endif
    SVAR phase = root:TrapSingle:phase
    SVAR failure = root:TrapSingle:failure
    phase = "READY"
    failure = ""
    return 0
End

Function ExC_ClearWorkingRun()
    TrapImage_ResetDetections()
    if (TrapImage_ClearWorkingImages() < 0)
        return ExC_Fail("Could not clear the current run's shared images.")
    endif
    TrapDisplay_ClearRunViews()
    NVAR initialCount = root:TrapSingle:initialCount
    NVAR attempts = root:TrapSingle:loadAttempts
    NVAR isolatedAt = root:TrapSingle:isolationFrequency
    NVAR bestVoltage = root:TrapSingle:bestVoltage
    NVAR twoParticles = root:TrapSingle:balanceTwoParticles
    NVAR noiseID = root:TrapSingle:balanceNoiseID
    NVAR dumped = root:TrapSingle:balanceDumped
    NVAR lastSingleV = root:TrapSingle:balanceLastSingleV
    NVAR lastSingleDiagonal = root:TrapSingle:balanceLastSingleDiagonal
    initialCount = 0
    attempts = 0
    isolatedAt = NaN
    bestVoltage = NaN
    twoParticles = 0
    noiseID = 0
    dumped = 0
    lastSingleV = NaN
    lastSingleDiagonal = NaN
    return ExC_ResetState()
End

// Undo only images and the last log row owned by this run.
Function ExC_ResetRun()
    if (!ExC_Ready())
        return -1
    endif
    NVAR row = root:TrapSingle:currentRunLogRow
    NVAR active = root:TrapSingle:runActive
    SVAR sideImages = root:TrapSingle:currentRunSideImages
    Wave logWave = root:TrapSingle:runLog
    Variable lastRow = DimSize(logWave, 0) - 1
    if (row >= 0 && row != lastRow)
        Print "Cannot reset run: its log row is no longer the most recent row."
        return -1
    endif
    Variable i, index
    for (i = 0; i < ItemsInList(sideImages); i += 1)
        index = str2num(StringFromList(i, sideImages))
        if (numtype(index) != 0)
            return ExC_Fail("Invalid saved side-image index for this run.")
        endif
        if (TrapImage_DeleteSideImage(index) < 0)
            return ExC_Fail("Could not delete a saved side image from this run.")
        endif
    endfor
    if (row >= 0)
        Redimension/N=(lastRow,9) logWave
    endif
    if (ExC_ClearWorkingRun() < 0)
        return -1
    endif
    row = -1
    active = 0
    sideImages = ""
    return 0
End

// Destructive data reset; never command a particle dump, voltage or frequency.
Function ExC_ResetExperiment()
    if (!ExC_Ready())
        return -1
    endif
    if (ExC_StopLiveMonitor() < 0)
        return -1
    endif
    if (TrapImage_DeleteAllSideImages() < 0)
        return ExC_Fail("Could not clear all saved side images.")
    endif
    Wave logWave = root:TrapSingle:runLog
    Redimension/N=(0,9) logWave
    if (ExC_ClearWorkingRun() < 0)
        return -1
    endif
    NVAR active = root:TrapSingle:runActive
    NVAR row = root:TrapSingle:currentRunLogRow
    SVAR sideImages = root:TrapSingle:currentRunSideImages
    NVAR currentFrequency = root:TrapSingle:currentFrequency
    active = 0
    row = -1
    sideImages = ""
    currentFrequency = NaN    // Actual hardware frequency is unchanged.
    return 0
End

Function ExC_WarnPhase(command, allowedPhases)
    String command, allowedPhases
    SVAR phase = root:TrapSingle:phase
    if (WhichListItem(phase, allowedPhases, ";") < 0)
        Printf "WARNING: %s called in phase %s (expected %s); continuing.\r", command, phase, allowedPhases
    endif
    return 0
End

Function ExC_WarnFrequency(command)
    String command
    NVAR currentFrequency = root:TrapSingle:currentFrequency
    if (currentFrequency != 60)
        Printf "WARNING: %s expects 60 Hz (last commanded frequency %g Hz); continuing.\r", command, currentFrequency
    endif
    return 0
End

// Only unlock the dedicated sequence buffer after acquisition has stopped.
// streamStart() in the packed experiment uses Make/O on this same wave.
Function ExC_ReleaseSequenceBuffer()
    SetDataFolder root:
    try
        MMI_ReleaseSequenceWave
        AbortOnRTE
        Wave/Z sequence = root:mySequenceWave
        if (WaveExists(sequence))
            SetWaveLock 0, root:mySequenceWave
            AbortOnRTE
        endif
    catch
        if (V_AbortCode != -4)
        	 Abort "Experiment cycle interrupted."
    	 endif
        String errorText = GetRTErrMessage()
        Variable ignored = GetRTError(1)
        return ExC_Fail("Could not release the top-camera sequence buffer: " + errorText)
    endtry
    return 0
End

// Stop the stream but keep the live windows showing their last frame.
Function ExC_SuspendLiveForSnap()
    NVAR liveRunning = root:TrapSingle:liveRunning
    if (!liveRunning)
        return 0
    endif
    TrapDisplay_PauseLive()
    try
        streamStop(); AbortOnRTE
    catch
        if (V_AbortCode != -4)
        	 Abort "Experiment cycle interrupted."
    	  endif
        String errorText = GetRTErrMessage()
        Variable ignored = GetRTError(1)
        return ExC_Fail("Could not stop top-camera live acquisition: " + errorText)
    endtry
    liveRunning = 0
    return ExC_ReleaseSequenceBuffer()
End

// Pause acquisition across camera switches; keep the last frames and window geometry.
Function ExC_PauseLive()
    return ExC_SuspendLiveForSnap()
End

Function ExC_ResumeLive()
    NVAR requested = root:TrapSingle:liveRequested
    NVAR liveRunning = root:TrapSingle:liveRunning
    NVAR topReady = root:TrapSingle:topReady
    if (!requested || liveRunning || !topReady)
        return 0
    endif
    SetDataFolder root:
    if (ExC_ReleaseSequenceBuffer() < 0)
        requested = 0
        return -1
    endif
    try
        MMI_ReleaseImageWave
        streamStart(); AbortOnRTE
        liveRunning = 1
        TrapDisplay_StartLive(); AbortOnRTE
    catch
        if (V_AbortCode != -4)
        	 Abort "Experiment cycle interrupted."
    	  endif
        String errorText = GetRTErrMessage()
        Variable ignored = GetRTError(1)
        requested = 0
        Print "WARNING: Live monitor disabled after failed start; enable it explicitly to retry."
        if (liveRunning)
            TrapDisplay_StopLive()
        endif
        liveRunning = 0
        try
            streamStop(); AbortOnRTE
        catch
            	if (V_AbortCode != -4)
        	   	Abort "Experiment cycle interrupted."
    	    	endif
            String stopError = GetRTErrMessage()
            Variable ignoredStop = GetRTError(1)
            return ExC_Fail("Live start failed: " + errorText + "; could not stop acquisition: " + stopError)
        endtry
        if (ExC_ReleaseSequenceBuffer() < 0)
            return ExC_Fail("Live start failed: " + errorText + "; sequence-buffer cleanup failed.")
        endif
        return ExC_Fail("Could not start top-camera live acquisition: " + errorText)
    endtry
    return 0
End

// Enable at any time after initialization; resume automatically on top-camera return.
Function ExC_StartLiveMonitor()
    if (!ExC_Ready())
        return -1
    endif
    NVAR requested = root:TrapSingle:liveRequested
    requested = 1
    NVAR topReady = root:TrapSingle:topReady
    if (!topReady)
        Print "Live monitor enabled; it will start when the top camera is prepared."
    endif
    return ExC_ResumeLive()
End

Function ExC_StopLiveMonitor()
    if (!ExC_Ready())
        return -1
    endif
    NVAR requested = root:TrapSingle:liveRequested
    requested = 0
    Variable result = ExC_PauseLive()
    TrapDisplay_StopLive()
    return result
End

// This view remains open and refreshes whenever a new baseline is captured.
Function ExC_ShowBackground()
    if (!ExC_Ready())
        return -1
    endif
    return TrapDisplay_ShowBackground()
End

// Show the pixelwise maximum residual measured during the last successful
// threshold calibration (not a single captured frame).
Function ExC_ShowCalibrationPeak()
    if (!ExC_Ready())
        return -1
    endif
    return TrapDisplay_ShowCalibrationPeak()
End

// Requires an empty trap. Average all available snaps over the requested
// interval and calibrate the fixed threshold from their signed residuals.
Function ExC_CalibrateBackground([calibrationSeconds])
    Variable calibrationSeconds
    if (!DataFolderExists("root:TrapSingle"))
        Print "Run ExC_Init(projectFolder) first."
        return -1
    endif
    if (ParamIsDefault(calibrationSeconds))
        calibrationSeconds = 5
    endif
    NVAR/Z topReady = root:TrapSingle:topReady
    if (!NVAR_Exists(topReady) || !topReady)
        return ExC_Fail("Prepare the top camera before empty-trap calibration.")
    endif
    if (numtype(calibrationSeconds) != 0 || calibrationSeconds <= 0)
        return ExC_Fail("Background calibration duration must be positive and finite.")
    endif
    NVAR calibrationReady = root:TrapSingle:calibrationReady
    NVAR diagnosticReady = root:TrapSingle:calibrationDiagnosticReady
    calibrationReady = 0
    diagnosticReady = 0
    TrapDisplay_RefreshCalibrationPeak()
    return ExC_CollectBackground(calibrationSeconds, 1)
End

// Loading refreshes the average without replacing its calibrated threshold.
Function ExC_RefreshBackground()
    return ExC_CollectBackground(5, 0)
End

// Stop live acquisition only once; takeone() then samples as fast as it can.
// Never use the locked sequence wave as a calibration or analysis input.
Function ExC_CollectBackground(seconds, calibrate)
    Variable seconds, calibrate
    NVAR backgroundReady = root:TrapSingle:backgroundReady
    NVAR liveRunning = root:TrapSingle:liveRunning
    Variable resumeMonitor = liveRunning
    Variable count = 0, failed = 0
    String failure = ""
    backgroundReady = 0
    if (resumeMonitor && ExC_SuspendLiveForSnap() < 0)
        return -1
    endif
    if (TrapImage_BeginBackgroundCollection(calibrate) < 0)
        failed = 1
        failure = "Could not start top-camera background collection."
    endif
    Variable startTicks = ticks
    Variable elapsed = 0
    if (!failed)
        do
            SetDataFolder root:
            try
                takeone(); AbortOnRTE
            catch
                if (V_AbortCode != -4)
                    Abort "Experiment cycle interrupted."
                endif
                failure = "Top-camera background capture failed: " + GetRTErrMessage()
                Variable ignored = GetRTError(1)
                failed = 1
            endtry
            if (failed)
                break
            endif
            if (TrapImage_AddBackgroundFrame() < 0)
                failed = 1
                failure = "Could not accumulate top-camera background frame."
                break
            endif
            count += 1
            elapsed = (ticks - startTicks) / 60
        while (elapsed < seconds)
        if (!failed && count < 2)
            failed = 1
            failure = "Background collection captured fewer than two frames."
        endif
        if (!failed && TrapImage_FinishBackgroundCollection(seconds, elapsed, calibrate) < 0)
            failed = 1
            failure = "Could not finish the top-camera background average."
        endif
    endif
    if (TrapImage_CancelBackgroundCollection() < 0)
        failed = 1
        failure = "Could not clear top-camera background collection state."
    endif
    if (resumeMonitor && ExC_ResumeLive() < 0)
        backgroundReady = 0
        if (calibrate)
            NVAR calibrationReady = root:TrapSingle:calibrationReady
            calibrationReady = 0
        endif
        return -1
    endif
    if (failed)
        backgroundReady = 0
        if (calibrate)
            NVAR calibrationReady = root:TrapSingle:calibrationReady
            calibrationReady = 0
        endif
        return ExC_Fail(failure)
    endif
    TrapDisplay_RefreshBackground()
    if (calibrate)
        TrapDisplay_RefreshCalibrationPeak()
    endif
    return 0
End

// Never analyze the sequence buffer: stop streaming briefly for a fresh snap.
Function ExC_CaptureRawTop()
    NVAR liveRunning = root:TrapSingle:liveRunning
    Variable resumeMonitor = liveRunning
    if (resumeMonitor && ExC_SuspendLiveForSnap() < 0)
        return -1
    endif
    SetDataFolder root:
    Variable snapFailed = 0
    String snapError = ""
    try
        takeone(); AbortOnRTE
    catch
        if (V_AbortCode != -4)
        	 Abort "Experiment cycle interrupted."
    	  endif
        snapError = GetRTErrMessage()
        Variable ignored = GetRTError(1)
        snapFailed = 1
    endtry
    // Resume even if the snap failed, but never analyze a failed capture.
    if (resumeMonitor && ExC_ResumeLive() < 0)
        if (snapFailed)
            Printf "Original top-camera capture error: %s\r", snapError
        endif
        return -1
    endif
    if (snapFailed)
        return ExC_Fail("Top-camera capture failed: " + snapError)
    endif
    return 0
End

// Background tasks do not run during long foreground procedures.
Function ExC_LiveSleep(seconds)
    Variable seconds
    NVAR liveRunning = root:TrapSingle:liveRunning
    if (!liveRunning)
        Sleep/S seconds
        return 0
    endif
    Variable endTicks = ticks + 60 * seconds
    do
        Variable remaining = (endTicks - ticks) / 60
        if (remaining <= 0)
            break
        endif
        Sleep/S min(0.2, remaining)
        TrapDisplay_DrawLive()
    while (1)
    return 0
End


Function ExC_PrepareTop()
    SetDataFolder root:
    Variable currentGain = 20
    NVAR topReady = root:TrapSingle:topReady
    topReady = 0
    NVAR liveRunning = root:TrapSingle:liveRunning
    Variable wasLive = liveRunning
    String camName = "camera1"
    if (ExC_PauseLive() < 0)
        return -1
    endif
    try
        if (!wasLive)
            streamStop(); AbortOnRTE
        endif
        MMI_ReleaseImageWave
    catch
       if (V_AbortCode != -4)
      	Abort "Experiment cycle interrupted."
    	endif
        String stopErrorText = GetRTErrMessage()
        Variable ignoredStop = GetRTError(1)
        return ExC_Fail("Top camera initialization failed: " + stopErrorText)
    endtry
    if (ExC_ReleaseSequenceBuffer() < 0)
        return -1
    endif
    try
        loadTopCam(); AbortOnRTE
        MMC_SetProperty /FREE /F=(currentGain) camName, "Gain"; AbortOnRTE // set gain to var up top
        MMC_SetExposure 15; AbortOnRTE // ms
    catch
    
        if (V_AbortCode != -4)
        	 Abort "Experiment cycle interrupted."
    	 endif
        String errorText = GetRTErrMessage()
        Variable ignored = GetRTError(1)
        return ExC_Fail("Top camera initialization failed: " + errorText)
    endtry
    topReady = 1
    if (ExC_ResumeLive() < 0)
        return -1
    endif
    return 0
End

Function ExC_SetVoltageChecked(voltage)
    Variable voltage
    if (numtype(voltage) != 0 || voltage < 0 || voltage > 300)
        return ExC_Fail("Requested voltage outside 0-300 V.")
    endif
    setV2(voltage)
    ExC_LiveSleep(2)
    Variable actual = getV2()
    Printf "Voltage requested: %.3f V\r", voltage
    Printf "Voltage readback:  %.3f V\r", actual
    Printf "Voltage difference: %.3f V\r", actual - voltage
    Variable tolerance = 0.05 * abs(voltage)
    if (numtype(actual) != 0 || abs(actual - voltage) > tolerance)
        return ExC_Fail("Voltage supply did not confirm requested voltage.")
    endif
    return 0
End

Function ExC_DumpAndRestore(dumpSeconds)
    Variable dumpSeconds
    if (numtype(dumpSeconds) != 0 || dumpSeconds <= 0)
        return ExC_Fail("Dump duration must be positive.")
    endif
    NVAR currentFrequency = root:TrapSingle:currentFrequency
    currentFrequency = NaN
    if (SetC1Frequency(1) < 0)
        return ExC_Fail("Could not set 1 Hz; particle NOT confirmed dumped.")
    endif
    Sleep/S dumpSeconds
    if (SetC1Frequency(60) < 0)
        return ExC_Fail("Dump issued, but 60 Hz restoration FAILED.")
    endif
    currentFrequency = 60
    return 0
End

Function ExC_Init(projectFolder)
    String projectFolder
    NewDataFolder/O root:TrapSingle
    Variable previousActive = 0, previousRow = -1
    String previousSideImages = ""
    NVAR/Z savedActive = root:TrapSingle:runActive
    NVAR/Z savedRow = root:TrapSingle:currentRunLogRow
    SVAR/Z savedSideImages = root:TrapSingle:currentRunSideImages
    if (NVAR_Exists(savedActive))
        previousActive = savedActive
    endif
    if (NVAR_Exists(savedRow))
        previousRow = savedRow
    endif
    if (SVAR_Exists(savedSideImages))
        previousSideImages = savedSideImages
    endif
    NVAR/Z previousRunning = root:TrapSingle:liveRunning
    if (NVAR_Exists(previousRunning) && previousRunning)
        if (ExC_PauseLive() < 0)
            return -1
        endif
    endif
    String/G root:TrapSingle:phase = "READY"
    String/G root:TrapSingle:failure = ""
    Variable/G root:TrapSingle:initialized = 0
    if (TrapImage_Init(projectFolder) < 0)
        return ExC_Fail("Python/image processing initialization failed.")
    endif
    TrapDisplay_Init()
    Wave/Z oldLog = root:TrapSingle:runLog
    if (!WaveExists(oldLog))
        // cycle, initial count, isolation Hz, best V, image, dump, loads, ID, extra particle
        Make/O/D/N=(0,9) root:TrapSingle:runLog
    elseif (DimSize(oldLog, 1) == 8)
        // Preserve older completed runs while adding the new flag column.
        Variable oldRows = DimSize(oldLog, 0)
        Redimension/N=(oldRows,9) oldLog
        oldLog[][8] = 0
    endif
    Variable/G root:TrapSingle:currentFrequency = NaN
    Variable/G root:TrapSingle:initialCount = 0
    Variable/G root:TrapSingle:loadAttempts = 0
    Variable/G root:TrapSingle:isolationFrequency = NaN
    Variable/G root:TrapSingle:bestVoltage = NaN
    Variable/G root:TrapSingle:balanceTwoParticles = 0
    Variable/G root:TrapSingle:balanceNoiseID = 0
    Variable/G root:TrapSingle:balanceDumped = 0
    Variable/G root:TrapSingle:balanceLastSingleV = NaN
    Variable/G root:TrapSingle:balanceLastSingleDiagonal = NaN
    Variable/G root:TrapSingle:topReady = 0
    Variable/G root:TrapSingle:liveRequested = 0
    Variable/G root:TrapSingle:liveRunning = 0
    Variable/G root:TrapSingle:runActive = previousActive
    Variable/G root:TrapSingle:currentRunLogRow = previousRow
    String/G root:TrapSingle:currentRunSideImages = previousSideImages
    NVAR initialized = root:TrapSingle:initialized
    if (ExC_PrepareTop() < 0)
        return -1
    endif
    Print "Initializing: commanding a 2-second trap dump before background calibration."
    if (ExC_DumpAndRestore(2) < 0)
        return -1
    endif
    if (ExC_CalibrateBackground() < 0)
        return -1
    endif
    initialized = 1
    return 0
End

// mode 0: detection-only; mode 1: strict tracking; mode 2: balance diagnostic.
Function ExC_Capture(mode)
    Variable mode
    if (!ExC_Ready())
        return -1
    endif
    NVAR topReady = root:TrapSingle:topReady
    if (!topReady)
        Print "WARNING: Top camera not marked prepared; capture may use the wrong camera. Continuing."
    endif
    ExC_BeginRunIfIdle()
    if (ExC_CaptureRawTop() < 0)
        return -1
    endif
    if (TrapImage_SubtractBackground() < 0)
        return ExC_Fail("Could not subtract the top-camera background.")
    endif
    Variable count
    if (mode == 0)
        count = TrapImage_Detect()
    else
        count = TrapImage_AnalyzeTracked()
    endif
    if (TrapDisplay_UpdateView(mode) < 0)
        return ExC_Fail("Could not update the top-camera display.")
    endif
    if (mode == 2 && count == -3)
        // Preserve an ambiguous two-particle frame for rollback diagnostics.
        // A missing target or ambiguity in a singleton remains a hard failure.
        Wave meta = root:TrapAnalysis:meta
        if (meta[0] >= 2)
            count = meta[0]
        endif
    endif
    if (mode != 0 && count == -2)
        return ExC_Fail("Tracked target disappeared.")
    endif
    if (mode != 0 && count == -3)
        return ExC_Fail("Tracked target match is new or ambiguous.")
    endif
    if (count < 0)
        return ExC_Fail("Top-camera detection or tracking failed.")
    endif
    Printf "Top-camera detections: %d\r", count
    return count
End

// One-shot diagnostics; the first one does not select a tracking target.
Function ExC_CaptureDetection()
    return ExC_Capture(0)
End

Function ExC_CaptureTracked()
    if (!ExC_Ready())
        return -1
    endif
    ExC_WarnPhase("ExC_CaptureTracked", "SINGLE_READY;BALANCED")
    ExC_WarnFrequency("ExC_CaptureTracked")
    Variable count = ExC_Capture(1)
    if (count != 1)
        return ExC_Fail("Tracking requires exactly one particle.")
    endif
    return count
End

Function ExC_SetFrequency(freq)
    Variable freq
    if (!ExC_Ready())
        return -1
    endif
    if (numtype(freq) != 0 || freq <= 0 || freq > 60)
        return ExC_Fail("Frequency must be in (0, 60] Hz.")
    endif
    if (SetC1Frequency(freq) < 0)
        return ExC_Fail("Channel 1 frequency command failed; check hardware.")
    endif
    NVAR currentFrequency = root:TrapSingle:currentFrequency
    currentFrequency = freq
    return 0
End

Function ExC_Restore60()
    if (ExC_SetFrequency(60) < 0)
        return ExC_Fail("60 Hz restoration failed; check hardware immediately.")
    endif
    return 0
End

// Test a single frequency with three detection-only frames, then restore 60 Hz.
// Returns 1 for three singleton frames or the maximum count otherwise.
Function ExC_TestFrequency(freq)
    Variable freq
    if (!ExC_Ready())
        return -1
    endif
    ExC_BeginRunIfIdle()
    if (ExC_SetFrequency(freq) < 0)
        ExC_Restore60()
        return -1
    endif
    ExC_LiveSleep(1)
    Variable i, count, maxCount = 0, allSingle = 1
    for (i = 0; i < 3; i += 1)
        count = ExC_Capture(0)
        if (count <= 0)
            return ExC_IsolationFailed("No particle or detection error in frequency test.")
        endif
        maxCount = max(maxCount, count)
        if (count != 1)
            allSingle = 0
        endif
        ExC_LiveSleep(0.2)
    endfor
    if (ExC_Restore60() < 0)
        return -1
    endif
    Printf "At %g Hz: %s; maximum count %d. Restored 60 Hz.\r", freq, SelectString(allSingle, "not consistently single", "three single frames"), maxCount
    if (allSingle)
        return 1
    endif
    return maxCount
End


Function ExC_LoadUntilDetected()
    if (!ExC_Ready())
        return -1
    endif
    NVAR topReady = root:TrapSingle:topReady
    if (!topReady)
        return ExC_Fail("Top camera not prepared. Run ExC_PrepareTop() before loading.")
    endif

    SVAR phase = root:TrapSingle:phase
    NVAR initialCount = root:TrapSingle:initialCount
    NVAR attempts = root:TrapSingle:loadAttempts

    ExC_StartRun()
    phase = "LOADING"
    NVAR backgroundReady = root:TrapSingle:backgroundReady
    NVAR topImageReady = root:TrapSingle:topImageReady
    backgroundReady = 0
    topImageReady = 0

    if (ExC_Restore60() < 0)
        return -1
    endif

    // Clear any tracking history from the previous cycle.
    TrapImage_ResetDetections()

    // Refresh the averaged baseline while the trap is empty.
    if (ExC_RefreshBackground() < 0)
        return -1
    endif

    attempts = 0

    Variable count, i
    Variable minCount

    do
        // Allow dust to settle before evaluation.
        ExC_LiveSleep(5)

        minCount = Inf

        // Require three consecutive frames with >1 particle.
        for (i = 0; i < 3; i += 1)
            count = ExC_CaptureDetection()
            if (count < 0)
                return -1
            endif

            minCount = min(minCount, count)

            if (i < 2)
                ExC_LiveSleep(1)
            endif

        endfor

        // All three captures contained at least one particles.
        if (minCount >= 1)
            initialCount = minCount
            phase = "LOADED"

            Printf "Confirmed at least one particles in 3 frames (minimum %d) after %d loader pulse(s).\r", minCount, attempts

            return minCount
        endif

        // Never use an occupied-trap image as the next subtraction background.
        // Dump even after the last unsuccessful loader pulse before stopping.
        if (ExC_DumpAndRestore(2) < 0)
            return -1
        endif
        if (attempts >= 10)
            return ExC_Fail("Could not confirm multiple particles after 10 loading attempts; trap dump commanded.")
        endif

        // Average a fresh empty-trap baseline before the next loader pulse.
        SetDataFolder root:
        Print "Loading not confirmed. Trap dump commanded; collecting a new background."
        if (ExC_RefreshBackground() < 0)
            return -1
        endif
        try
            Print "Loading"
            shakePart(); AbortOnRTE
            ExC_LiveSleep(2)
            loadPart(); AbortOnRTE
        catch
            // Only handle runtime errors here. Let user aborts and other aborts stop execution.
    		   if (V_AbortCode != -4)
        		   Abort "Experiment cycle interrupted."
    		   endif

            String errorText = GetRTErrMessage()
            Variable ignored = GetRTError(1)
            return ExC_Fail("Particle loader failed: " + errorText)
        endtry

        attempts += 1

    while (1)
End


// Restore even after a failed isolation attempt. Never dump on failure.
Function ExC_IsolationFailed(reason)
    String reason
    if (ExC_Restore60() < 0)
        Printf "Original isolation error: %s\r", reason
        return -1
    endif
    return ExC_Fail(reason)
End

// A singleton must persist at 60 Hz before selecting its track ID.
Function ExC_ConfirmSingleton()
    if (!ExC_Ready())
        return -1
    endif
    SVAR phase = root:TrapSingle:phase
    ExC_WarnFrequency("ExC_ConfirmSingleton")
    ExC_LiveSleep(1)
    Variable i, count
    for (i = 0; i < 3; i += 1)
        count = ExC_Capture(0)
        if (count < 0)
            return -1
        endif
        if (count != 1)
            return ExC_Fail("Not exactly one particle at 60 Hz.")
        endif
        ExC_LiveSleep(0.2)
    endfor
    TrapImage_ResetDetections()
    // First frame selects the only region; subsequent frames must match it.
    for (i = 0; i < 3; i += 1)
        count = ExC_Capture(1)
        if (count < 0)
            return -1
        endif
        if (count != 1)
            return ExC_Fail("Particle count changed while confirming track.")
        endif
        ExC_LiveSleep(0.2)
    endfor
    phase = "SINGLE_READY"
    NVAR targetID = root:TrapAnalysis:targetID
    Printf "Confirmed single tracked particle, ID %d.\r", targetID
    return 0
End

Function ExC_IsolateUntilOne(minFreq, freqStep)
    Variable minFreq, freqStep
    if (!ExC_Ready())
        return -1
    endif
    SVAR phase = root:TrapSingle:phase
    NVAR isolatedAt = root:TrapSingle:isolationFrequency
    ExC_WarnPhase("ExC_IsolateUntilOne", "LOADED")
    if (numtype(minFreq) != 0 || numtype(freqStep) != 0 || minFreq <= 0 || minFreq > 60 || freqStep <= 0)
        return ExC_Fail("Invalid isolation frequency range or step.")
    endif
    ExC_BeginRunIfIdle()
    phase = "ISOLATING"
    isolatedAt = NaN
    if (ExC_Restore60() < 0)
        return -1
    endif
    Variable freq = 60, count, i, allSingle, sawMultiple
    do
        ExC_LiveSleep(1)
        allSingle = 1
        sawMultiple = 0
        for (i = 0; i < 3; i += 1)
            count = ExC_Capture(0)
            if (count < 0)
                return ExC_IsolationFailed("Detection failed during isolation.")
            endif
            if (count == 0)
                return ExC_IsolationFailed("No particles remain during isolation.")
            endif
            if (count != 1)
                allSingle = 0
                sawMultiple = 1
            endif
            ExC_LiveSleep(0.2)
        endfor
        if (allSingle)
            isolatedAt = freq
            if (ExC_Restore60() < 0)
                return -1
            endif
            return ExC_ConfirmSingleton()
        endif
        if (!sawMultiple || freq <= minFreq)
            return ExC_IsolationFailed("No confirmed singleton by minimum frequency.")
        endif
        freq = max(minFreq, freq - freqStep)
        if (ExC_SetFrequency(freq) < 0)
            return ExC_IsolationFailed("Cannot lower isolation frequency.")
        endif
    while (1)
End

// A close second particle is an explicit safety dump, not an ordinary failed measurement.
Function ExC_DumpCloseNoise()
    if (ExC_DumpAndRestore(2) < 0)
        return -1
    endif
    NVAR dumped = root:TrapSingle:balanceDumped
    dumped = 1
    return ExC_Fail("Second particle within 150 px horizontally; trap dump commanded.")
End

// Return the other particle's ID only if both identities and separation are safe.
// A historic diagonal is supplied only at the rollback voltage.
Function ExC_ValidateBalancePair(expectedNoiseID, historicDiagonal, requireMatched)
    Variable expectedNoiseID, historicDiagonal, requireMatched
    Wave meta = root:TrapAnalysis:meta
    Wave regions = root:TrapAnalysis:regions
    NVAR targetID = root:TrapAnalysis:targetID
    if (meta[0] != 2 || DimSize(regions, 0) != 2 || targetID <= 0)
        return ExC_Fail("Balance diagnostic did not contain exactly two tracked particles.")
    endif
    Variable i, targetRow = -1, noiseRow = -1
    for (i = 0; i < 2; i += 1)
        if (regions[i][1] == targetID)
            targetRow = i
        else
            noiseRow = i
        endif
    endfor
    if (targetRow < 0 || noiseRow < 0 || regions[noiseRow][1] <= 0 || (expectedNoiseID > 0 && regions[noiseRow][1] != expectedNoiseID))
        return ExC_Fail("Cannot preserve target and noise particle identities.")
    endif
    if (numtype(regions[targetRow][6]) != 0 || numtype(regions[noiseRow][6]) != 0)
        return ExC_Fail("Particle horizontal position is unavailable.")
    endif
    if (abs(regions[targetRow][6] - regions[noiseRow][6]) <= 150)
        return ExC_DumpCloseNoise()
    endif
    if (meta[2] != 1 || regions[targetRow][10] != 1 || numtype(meta[3]) != 0 || meta[3] <= 0)
        return ExC_Fail("Original tracked particle is missing or ambiguous.")
    endif
    if (requireMatched && regions[noiseRow][10] != 1)
        return ExC_Fail("Second particle did not retain an unambiguous track.")
    endif
    if (numtype(historicDiagonal) == 0 && (historicDiagonal <= 0 || abs(meta[3] - historicDiagonal) > 0.1 * historicDiagonal))
        return ExC_Fail("Target diagonal differs by more than 10% at the last single-particle voltage.")
    endif
    return regions[noiseRow][1]
End

// Called only after a frame first shows more than one particle during balancing.
// Return 1 to remeasure the interrupted voltage; -1 on a safety failure.
Function ExC_RecoverBalance()
    NVAR lastV = root:TrapSingle:balanceLastSingleV
    NVAR historicDiagonal = root:TrapSingle:balanceLastSingleDiagonal
    NVAR noiseID = root:TrapSingle:balanceNoiseID
    NVAR twoParticles = root:TrapSingle:balanceTwoParticles
    if (numtype(lastV) != 0 || numtype(historicDiagonal) != 0 || historicDiagonal <= 0)
        return ExC_Fail("No confirmed single-particle voltage available for balance rollback.")
    endif
    Variable rollbackV = lastV, baseline = historicDiagonal
    if (ExC_SetVoltageChecked(rollbackV) < 0)
        return -1
    endif
    ExC_LiveSleep(2)
    Variable count = ExC_Capture(2), candidate
    if (count < 0)
        return -1
    endif
    if (count == 1)
        if (ExC_CheckBalanceFrame(count, rollbackV) < 0)
            return -1
        endif
        return 1
    endif
    if (count != 2)
        return ExC_Fail("Unexpected particle count during balance rollback.")
    endif
    candidate = ExC_ValidateBalancePair(0, baseline, 0)
    if (candidate < 0)
        return -1
    endif
    // Confirm that the new particle keeps its own ID in a second diagnostic frame.
    count = ExC_Capture(2)
    if (count < 0)
        return -1
    endif
    if (count == 1)
        if (ExC_CheckBalanceFrame(count, rollbackV) < 0)
            return -1
        endif
        return 1
    endif
    if (count != 2)
        return ExC_Fail("Unexpected particle count during balance confirmation.")
    endif
    if (ExC_ValidateBalancePair(candidate, baseline, 1) < 0)
        return -1
    endif
    noiseID = candidate
    twoParticles = 1
    TrapDisplay_UpdateView(1)
    return 1
End

// Return 0 for a usable frame, 1 if measurement must restart after rollback.
Function ExC_CheckBalanceFrame(count, voltage)
    Variable count, voltage
    Wave meta = root:TrapAnalysis:meta
    NVAR lastV = root:TrapSingle:balanceLastSingleV
    NVAR lastDiagonal = root:TrapSingle:balanceLastSingleDiagonal
    NVAR noiseID = root:TrapSingle:balanceNoiseID
    if (count < 0)
        return -1
    endif
    if (count == 1)
        if (meta[2] != 1 || numtype(meta[3]) != 0 || meta[3] <= 0)
            return ExC_Fail("Balance frame lost the confirmed target.")
        endif
        lastV = voltage
        lastDiagonal = meta[3]
        noiseID = 0    // A later second particle must be confirmed again.
        return 0
    endif
    if (count != 2)
        return ExC_Fail("Balance frame contains no target or more than two particles.")
    endif
    if (noiseID > 0)
        if (ExC_ValidateBalancePair(noiseID, NaN, 1) < 0)
            return -1
        endif
        return 0
    endif
    return ExC_RecoverBalance()
End

Function ExC_MeasureAt(voltage, frames)
    Variable voltage, frames
    if (!ExC_Ready())
        return NaN
    endif
    ExC_WarnPhase("ExC_MeasureAt", "SINGLE_READY;BALANCING;BALANCED")
    ExC_WarnFrequency("ExC_MeasureAt")
    if (numtype(frames) != 0 || frames < 1 || frames != trunc(frames))
        ExC_Fail("Frame count must be a positive integer.")
        return NaN
    endif
    ExC_BeginRunIfIdle()
    TrapDisplay_ShowBalanceGraph()
    Variable actual, total, i, count, frameResult, retry = 0
    Variable tolerance = 0.05 * abs(voltage)
    Wave meta = root:TrapAnalysis:meta
    do
        if (ExC_SetVoltageChecked(voltage) < 0)
            ExC_Fail("Voltage command/readback failed.")
            return NaN
        endif
        ExC_LiveSleep(0.5)
        actual = getV2()
        if (numtype(actual) != 0 || abs(actual - voltage) > tolerance)
            ExC_Fail("Voltage readback failed during measurement.")
            return NaN
        endif
        total = 0
        frameResult = 0
        for (i = 0; i < frames; i += 1)
            count = ExC_Capture(2)
            frameResult = ExC_CheckBalanceFrame(count, actual)
            if (frameResult < 0)
                return NaN
            endif
            if (frameResult == 1)
                break    // Rollback changed voltage; discard this partial average.
            endif
            total += meta[3]    // Always the original target, never the noise particle.
        endfor
        if (frameResult == 0)
            break
        endif
        retry += 1
        if (retry > 1)
            ExC_Fail("Second particle repeatedly interrupted the same balance measurement.")
            return NaN
        endif
    while (1)
    Variable diagonal = total / frames
    TrapDisplay_AddBalancePoint(actual, diagonal)
    Printf "Voltage readback %g V: mean diagonal %g px (%d frames).\r", actual, diagonal, frames
    return diagonal
End

Function ExC_BalanceUntilMinimum(startV)
    Variable startV
    if (!ExC_Ready())
        return NaN
    endif
    SVAR phase = root:TrapSingle:phase
    NVAR bestVoltage = root:TrapSingle:bestVoltage
    ExC_WarnPhase("ExC_BalanceUntilMinimum", "SINGLE_READY;BALANCED")
    if (numtype(startV) != 0 || startV < 0 || startV > 300)
        ExC_Fail("Starting voltage must be between 0 and 300 V.")
        return NaN
    endif
    ExC_BeginRunIfIdle()
    ExC_WarnFrequency("ExC_BalanceUntilMinimum")
    phase = "BALANCING"
    TrapDisplay_ResetBalanceGraph()
    NVAR noiseID = root:TrapSingle:balanceNoiseID
    NVAR twoParticles = root:TrapSingle:balanceTwoParticles
    NVAR lastSingleV = root:TrapSingle:balanceLastSingleV
    NVAR lastDiagonal = root:TrapSingle:balanceLastSingleDiagonal
    noiseID = 0
    twoParticles = 0
    lastSingleV = NaN
    lastDiagonal = NaN
    // The isolation confirmation is a valid last-single entry if the very
    // first balance frame already contains an extra particle.
    Wave previousMeta = root:TrapAnalysis:meta
    NVAR topImageReady = root:TrapSingle:topImageReady
    if (topImageReady && previousMeta[0] == 1 && previousMeta[2] == 1 && numtype(previousMeta[3]) == 0 && previousMeta[3] > 0)
        Variable previousV = getV2()
        if (numtype(previousV) == 0 && previousV >= 0 && previousV <= 300)
            lastSingleV = previousV
            lastDiagonal = previousMeta[3]
        endif
    endif
    Variable bestV = startV, step = 10, direction = -1, trialV, trialL, bestL, i
    bestL = ExC_MeasureAt(bestV, 5)
    if (numtype(bestL) != 0)
        return NaN
    endif
    TrapDisplay_MarkLatestBest(bestL)
    for (i = 0; i < 80 && step > 0.25; i += 1)
        trialV = max(0, min(300, bestV + direction * step))
        if (trialV == bestV)
            direction = -direction
            step /= 2
            continue
        endif
        trialL = ExC_MeasureAt(trialV, 5)
        if (numtype(trialL) != 0)
            return NaN
        endif
        if (trialL + 2 < bestL)
            bestV = trialV
            bestL = trialL
            TrapDisplay_MarkLatestBest(bestL)
        else
            direction = -direction
            step /= 2
        endif
    endfor
    if (step > 0.25)
        ExC_Fail("Balance search reached 80 iterations.")
        return NaN
    endif
    if (ExC_SetVoltageChecked(bestV) < 0)
        ExC_Fail("Could not return to best balance voltage.")
        return NaN
    endif
    ExC_LiveSleep(0.5)
    Variable finalCount, finalStatus
    for (i = 0; i < 2; i += 1)
        finalCount = ExC_Capture(2)
        finalStatus = ExC_CheckBalanceFrame(finalCount, bestV)
        if (finalStatus < 0)
            return NaN
        endif
        if (finalStatus == 0)
            break
        endif
        if (ExC_SetVoltageChecked(bestV) < 0)
            return NaN
        endif
        ExC_LiveSleep(0.5)
    endfor
    if (finalStatus != 0)
        ExC_Fail("Could not confirm the final balance frame after rollback.")
        return NaN
    endif
    bestVoltage = bestV
    phase = "BALANCED"
    Printf "Minimum identified: %g V, %g px.\r", bestV, bestL
    return bestV
End

Function ExC_SaveSideImage(cycle)
    Variable cycle
    if (!ExC_Ready())
        return -1
    endif
    SVAR phase = root:TrapSingle:phase
    NVAR topReady = root:TrapSingle:topReady
    ExC_WarnPhase("ExC_SaveSideImage", "BALANCED")
    if (numtype(cycle) != 0 || cycle < 1 || cycle != trunc(cycle))
        return ExC_Fail("Side image index must be a positive integer.")
    endif
    if (TrapImage_SideImageExists(cycle))
        return ExC_Fail("Side image already exists; choose a new index.")
    endif
    ExC_BeginRunIfIdle()
    SetDataFolder root:
    if (TrapImage_SaveTopImage() < 0)
        Print "WARNING: No processed top-camera frame to preserve; continuing with side-camera capture."
    endif
    if (ExC_PauseLive() < 0)
        return -1
    endif
    topReady = 0
    try
        loadSideCam(); AbortOnRTE
        takeone(); AbortOnRTE
    catch
    	// Only handle runtime errors here. Let user aborts and other aborts stop execution.
    	 if (V_AbortCode != -4)
        	 Abort "Experiment cycle interrupted."
    	  endif
    	  String errorText = GetRTErrMessage()
    	 Variable ignored = GetRTError(1)
        return ExC_Fail("Side-camera capture failed: " + errorText)
    endtry
    if (TrapImage_SaveSideImage(cycle) < 0)
        return ExC_Fail("Could not save the side-camera image.")
    endif
    SVAR sideImages = root:TrapSingle:currentRunSideImages
    sideImages += num2istr(cycle) + ";"
    if (TrapDisplay_ShowSideImage(cycle) < 0)
        return ExC_Fail("Could not display the saved side-camera image.")
    endif
    phase = "IMAGE_SAVED"
    return 0
End

// Explicit command, intentionally separate from every manual stage above.
Function ExC_DumpExplicit([dumpSeconds])
    Variable dumpSeconds
    if (!ExC_Ready())
        return -1
    endif
    if (ParamIsDefault(dumpSeconds))
        dumpSeconds = 2
    endif
    SVAR phase = root:TrapSingle:phase
    ExC_WarnPhase("ExC_DumpExplicit", "IMAGE_SAVED")
    ExC_BeginRunIfIdle()
    NVAR calibrationReady = root:TrapSingle:calibrationReady
    calibrationReady = 0
    if (ExC_DumpAndRestore(dumpSeconds) < 0)
        return ExC_Fail("Dump or frequency restoration failed; check hardware.")
    endif
    // Side imaging leaves the side camera selected. Recalibrate only after the
    // dump and successful return to the top camera, before another run starts.
    if (ExC_PrepareTop() < 0)
        return ExC_Fail("Dump commanded; could not prepare top camera for calibration.")
    endif
    if (ExC_CalibrateBackground() < 0)
        return ExC_Fail("Dump commanded; empty-trap calibration failed.")
    endif
    phase = "DUMPED"
    NVAR runActive = root:TrapSingle:runActive
    runActive = 0
    return 0
End

// Initialize first, then call manual stages or this finite full-cycle entry point.
// Each explicit dump prepares and calibrates the top camera for the next cycle.
// A forced retry still stops if dumping, resetting, or camera recovery fails.
Function ExC_RecoverFailedCycle(dumpSeconds, startedLoading)
    Variable dumpSeconds, startedLoading
    SVAR failure = root:TrapSingle:failure
    NVAR balanceDumped = root:TrapSingle:balanceDumped
    Printf "Forced cycle retry after: %s\r", failure
    if (!balanceDumped)
        if (ExC_DumpAndRestore(dumpSeconds) < 0)
            return -1
        endif
    endif
    if (startedLoading)
        if (ExC_ResetRun() < 0)
            return ExC_Fail("Forced cycle retry could not reset the failed run.")
        endif
    else
        // No new run owns a log row yet; do not reset a previous cycle's row.
        if (ExC_ResetState() < 0)
            return -1
        endif
    endif
    NVAR calibrationReady = root:TrapSingle:calibrationReady
    calibrationReady = 0
    if (ExC_PrepareTop() < 0)
        return ExC_Fail("Forced cycle retry could not prepare the top camera.")
    endif
    if (ExC_CalibrateBackground() < 0)
        return ExC_Fail("Forced cycle retry could not calibrate the empty trap.")
    endif
    return 0
End

Function ExC_RunCycles(startV, cycleLimit, minFreq, freqStep, [dumpSeconds, forceCycle])
    Variable startV, cycleLimit, minFreq, freqStep, dumpSeconds, forceCycle
    if (ParamIsDefault(dumpSeconds))
        dumpSeconds = 2
    endif
    if (ParamIsDefault(forceCycle))
        forceCycle = 0
    endif
    if (numtype(cycleLimit) != 0 || cycleLimit < 1 || cycleLimit != trunc(cycleLimit) || numtype(startV) != 0 || startV < 0 || startV > 300 || numtype(minFreq) != 0 || minFreq <= 0 || minFreq > 60 || numtype(freqStep) != 0 || freqStep <= 0 || numtype(dumpSeconds) != 0 || dumpSeconds <= 0 || numtype(forceCycle) != 0 || (forceCycle != 0 && forceCycle != 1))
        Print "Invalid cycle parameters."
        return -1
    endif
    if (!ExC_Ready())
        return -1
    endif
    Variable i = 0, row, cycle, result, completed, startedLoading
    Wave logWave = root:TrapSingle:runLog
    NVAR initialCount = root:TrapSingle:initialCount
    NVAR isolatedAt = root:TrapSingle:isolationFrequency
    NVAR attempts = root:TrapSingle:loadAttempts
    NVAR targetID = root:TrapAnalysis:targetID
    NVAR twoParticles = root:TrapSingle:balanceTwoParticles
    NVAR runActive = root:TrapSingle:runActive
    NVAR currentRunLogRow = root:TrapSingle:currentRunLogRow
    NVAR topReady = root:TrapSingle:topReady
    SVAR phase = root:TrapSingle:phase
    
    if (ExC_DumpExplicit(dumpSeconds=dumpSeconds) < 0)
       Print "Failure to dump particle at start of RunCycle"
       return -1
    endif
    
    do
        if (TrapDisplay_SideWindowOpen())
            TrapDisplay_CloseSideWindow()
        endif
        
        completed = 0
        startedLoading = 0

        do
        	   
            if (ExC_SetVoltageChecked(startV) < 0)
                break
            endif
            // Loading checks topReady before claiming a run. Preserve an older
            // completed row if this precondition fails.
            startedLoading = topReady
            if (ExC_LoadUntilDetected() < 0)
                break
            endif
            if (ExC_IsolateUntilOne(minFreq, freqStep) < 0)
                break
            endif
            result = ExC_BalanceUntilMinimum(startV)
            if (numtype(result) != 0)
                break
            endif
            row = DimSize(logWave, 0)
            cycle = row + 1
            Redimension/N=(row+1,9) logWave
            logWave[row][0] = cycle
            logWave[row][1] = initialCount
            logWave[row][2] = isolatedAt
            logWave[row][3] = result
            logWave[row][4] = 0
            logWave[row][5] = 0
            logWave[row][6] = attempts
            logWave[row][7] = targetID
            logWave[row][8] = 0
            currentRunLogRow = row
            if (ExC_SaveSideImage(cycle) < 0)
                break
            endif
            logWave[row][4] = 1
            if (ExC_DumpExplicit(dumpSeconds=dumpSeconds) < 0)
                break
            endif
            if (ExC_SetVoltageChecked(startV) < 0)
                break
            endif
            logWave[row][5] = 1
            logWave[row][8] = twoParticles
            phase = "COMPLETE"
            runActive = 0
            completed = 1
        while (0)
        if (!completed)
            if (!forceCycle || ExC_RecoverFailedCycle(dumpSeconds, startedLoading) < 0)
                return -1
            endif
            continue
        endif
        i += 1
    while (i < cycleLimit)
    return 0
End
