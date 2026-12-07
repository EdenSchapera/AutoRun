#pragma TextEncoding = "UTF-8"
#pragma rtGlobals=3

// Python and image-processing bridge for ExperimentControl.ipf.
// Load both this procedure and Display.ipf alongside ExperimentControl.ipf.
// Detection uses config/detection_settings.json via trap_bridge.py.
// Region columns: label, ID, x0,y0,x1,y1,cx,cy,area,diagonal,status,
//                 score,margin,previousLabel. Status 0=new, 1=matched, 2=ambiguous.
// Meta: count, targetID, targetStatus, diagonal, area, nextID, threshold, cx, cy.

Function TrapImage_Init(projectFolder)
    String projectFolder
    String envFolder = projectFolder + "\\.venv"

    PythonEnv
    if (V_PythonRunning)
        String version = StringByKey("VERSION", S_PythonEnvInfo, "=", ";")
        String activeHome = StringByKey("HOME", S_PythonEnvInfo, "=", ";")
        if (!StringMatch(version, "3.13*"))
            Print "Wrong Python version. Restart Igor to change environments."
            return -1
        endif
        if (CmpStr(activeHome, envFolder, 0) != 0)
            Print "Wrong Python environment. Restart Igor to change environments."
            return -1
        endif
        Print "Correct Python 3.13 environment already running."
    else
        PythonEnv/Z activate = envFolder
        if (V_flag)
            Printf "Cannot activate Python environment: %s\r", envFolder
            return -1
        endif
    endif

    Print "Python environment selected:"
    Print S_PythonEnvInfo

    NewDataFolder/O root:TrapAnalysis
    Make/O/D/N=(0,14) root:TrapAnalysis:regions
    Make/O/D/N=(0,14) root:TrapAnalysis:previous
    Make/O/D/N=9 root:TrapAnalysis:meta
    Variable/G root:TrapAnalysis:nextID = 1
    Variable/G root:TrapAnalysis:targetID = 0
    String/G root:TrapAnalysis:projectFolder = projectFolder
    Make/O/D/N=(0,14) root:TrapSingle:regions
    Make/O/D/N=5 root:TrapSingle:stats
    Make/O/D/N=(1,1) root:TrapSingle:subtractedTopImage
    Make/O/D/N=1 root:TrapSingle:calibrationResult
    Make/O/D/N=(1,1) root:TrapSingle:backgroundCandidate
    Make/O/D/N=(1,1) root:TrapSingle:calibrationPeakCandidate
    Make/O/D/N=4 root:TrapSingle:calibrationPeakInfo
    Variable/G root:TrapSingle:backgroundReady = 0
    Variable/G root:TrapSingle:topImageReady = 0
    Variable/G root:TrapSingle:calibrationReady = 0
    Variable/G root:TrapSingle:calibrationDiagnosticReady = 0

    Python/Z execute = "import igorpro"
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    Python/Z execute = "import sys"
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    Python/Z execute = "sys.path.insert(0, igorpro.string('root:TrapAnalysis:projectFolder').value())"
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    Python/Z execute = "import trap_bridge"
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    return 0
End

// Accumulate the mean and (when calibrating) the maximum blurred blank frame.
// Never retain all camera frames or alter the camera-owned image wave.
Function TrapImage_BeginBackgroundCollection(calibrate)
    Variable calibrate
    String command
    sprintf command, "trap_bridge.begin_background_collection(%d)", calibrate
    Python/Z execute = command
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    return 0
End

Function TrapImage_AddBackgroundFrame()
    Wave/Z image = root:myImageWave
    if (!WaveExists(image) || WaveDims(image) != 2 || DimSize(image, 0) < 1 || DimSize(image, 1) < 1)
        Print "No valid 2D top-camera background frame."
        return -1
    endif
    Python/Z execute = "trap_bridge.add_background_wave('root:myImageWave')"
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    return 0
End

Function TrapImage_CancelBackgroundCollection()
    Python/Z execute = "trap_bridge.cancel_background_collection()"
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    return 0
End

// Transfer a complete average before committing the calibrated threshold.
Function TrapImage_FinishBackgroundCollection(duration, elapsed, calibrate)
    Variable duration, elapsed, calibrate
    Wave candidate = root:TrapSingle:backgroundCandidate
    Wave result = root:TrapSingle:calibrationResult
    Wave peakCandidate = root:TrapSingle:calibrationPeakCandidate
    Wave peakInfo = root:TrapSingle:calibrationPeakInfo
    String command
    sprintf command, "_trap_background, _trap_calibration_result = trap_bridge.finish_background_collection(%.9g, %.9g)", duration, elapsed
    Python/Z execute = command, array = {"_trap_background", candidate}
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    Python/Z array = {"_trap_calibration_result", result}
    if (V_flag)
        Print S_PythonError
        return -1
    endif
    if (WaveDims(candidate) != 2 || DimSize(candidate, 0) < 1 || DimSize(candidate, 1) < 1)
        Print "Background collection did not return a valid average."
        return -1
    endif
    if (calibrate)
        if (numtype(result[0]) != 0 || result[0] <= 0)
            Print "Background calibration did not return a valid threshold."
            return -1
        endif
        Python/Z execute = "_trap_peak_residual, _trap_peak_info = trap_bridge.background_diagnostics()", array = {"_trap_peak_residual", peakCandidate}
        if (V_flag)
            Print S_PythonError
            return -1
        endif
        Python/Z array = {"_trap_peak_info", peakInfo}
        if (V_flag)
            Print S_PythonError
            return -1
        endif
        if (WaveDims(peakCandidate) != 2 || DimSize(peakCandidate, 0) != DimSize(candidate, 0) || DimSize(peakCandidate, 1) != DimSize(candidate, 1) || numtype(peakInfo[3]) != 0 || peakInfo[3] < 0 || peakInfo[0] < 0 || peakInfo[0] >= DimSize(candidate, 0) || peakInfo[1] < 0 || peakInfo[1] >= DimSize(candidate, 1) || peakInfo[2] < 1)
            Print "Calibration peak diagnostic is incomplete."
            return -1
        endif
        sprintf command, "trap_bridge.save_background_threshold(%.9g, %.9g)", duration, elapsed
        Python/Z execute = command
        if (V_flag)
            Print S_PythonError
            return -1
        endif
    endif
    NVAR backgroundReady = root:TrapSingle:backgroundReady
    NVAR topImageReady = root:TrapSingle:topImageReady
    backgroundReady = 0
    topImageReady = 0
    Duplicate/O candidate, root:TrapSingle:backgroundImage
    backgroundReady = 1
    if (calibrate)
        Duplicate/O peakCandidate, root:TrapSingle:calibrationPeakResidual
        NVAR diagnosticReady = root:TrapSingle:calibrationDiagnosticReady
        diagnosticReady = 1
        NVAR ready = root:TrapSingle:calibrationReady
        ready = 1
        Printf "Calibrated fixed detection threshold: %g camera units.\r", result[0]
        Printf "Largest blurred positive empty-frame residual: %g at (x=%d, y=%d), calibration frame %d (1-based).\r", peakInfo[3], peakInfo[0], peakInfo[1], peakInfo[2]
    endif
    return 0
End

// Keep single-snap storage for diagnostics; loading uses the averaged collection.
Function TrapImage_SaveBackground()
    NVAR backgroundReady = root:TrapSingle:backgroundReady
    NVAR topImageReady = root:TrapSingle:topImageReady
    backgroundReady = 0
    topImageReady = 0
    Wave/Z image = root:myImageWave
    if (!WaveExists(image) || WaveDims(image) != 2 || DimSize(image, 0) < 1 || DimSize(image, 1) < 1)
        Print "No valid 2D top-camera background image."
        return -1
    endif
    Duplicate/O image, root:TrapSingle:backgroundImage
    backgroundReady = 1
    return 0
End

// Use a double-precision destination so negative differences never wrap.
Function TrapImage_SubtractBackground()
    NVAR backgroundReady = root:TrapSingle:backgroundReady
    NVAR topImageReady = root:TrapSingle:topImageReady
    topImageReady = 0
    Wave/Z image = root:myImageWave
    Wave/Z background = root:TrapSingle:backgroundImage
    if (!backgroundReady || !WaveExists(image) || !WaveExists(background) || WaveDims(image) != 2 || WaveDims(background) != 2)
        Print "Top-camera image or background is missing."
        return -1
    endif
    if (DimSize(image, 0) != DimSize(background, 0) || DimSize(image, 1) != DimSize(background, 1))
        Print "Top-camera image and background dimensions do not match."
        return -1
    endif
    Wave difference = root:TrapSingle:subtractedTopImage
    Redimension/N=(DimSize(image, 0), DimSize(image, 1)) difference
    difference = image[p][q] - background[p][q]
    topImageReady = 1
    return 0
End

// Detect without assigning a tracking target. Only top-camera waves belong here.
Function TrapImage_Detect()
    NVAR calibrationReady = root:TrapSingle:calibrationReady
    if (!calibrationReady)
        Print "Calibrate the empty-trap detection threshold before detecting."
        return -1
    endif
    Wave/Z image = root:TrapSingle:subtractedTopImage
    if (!WaveExists(image) || WaveDims(image) != 2)
        Print "No 2D top-camera image wave."
        return -1
    endif
    Wave regions = root:TrapSingle:regions
    Wave stats = root:TrapSingle:stats
    Python/Z execute = "_trap_single_regions, _trap_single_stats = trap_bridge.detect_wave('root:TrapSingle:subtractedTopImage')", array = {"_trap_single_regions", regions}
    if (V_flag)
        Redimension/N=(0,14) regions
        stats[0] = 0
        Print S_PythonError
        return -1
    endif
    Python/Z array = {"_trap_single_stats", stats}
    if (V_flag)
        Redimension/N=(0,14) regions
        stats[0] = 0
        Print S_PythonError
        return -1
    endif
    return stats[0]
End

// Track only after ExperimentControl.ipf has confirmed a singleton.
Function TrapImage_AnalyzeTracked()
    NVAR calibrationReady = root:TrapSingle:calibrationReady
    if (!calibrationReady)
        Print "Calibrate the empty-trap detection threshold before tracking."
        return -1
    endif
    Wave/Z image = root:TrapSingle:subtractedTopImage
    if (!WaveExists(image) || WaveDims(image) != 2)
        Print "No 2D top-camera image wave."
        return -1
    endif
    Duplicate/O root:TrapAnalysis:regions, root:TrapAnalysis:previous
    Wave regions = root:TrapAnalysis:regions
    Wave meta = root:TrapAnalysis:meta
    NVAR nextID = root:TrapAnalysis:nextID
    NVAR targetID = root:TrapAnalysis:targetID
    String command
    sprintf command, "_trap_table, _trap_meta = trap_bridge.analyze_wave('root:TrapSingle:subtractedTopImage', 'root:TrapAnalysis:previous', %d, %d)", nextID, targetID
    Python/Z execute = command, array = {"_trap_table", regions}
    if (V_flag)
        Redimension/N=(0,14) root:TrapSingle:regions
        Print S_PythonError
        return -1
    endif
    Python/Z array = {"_trap_meta", meta}
    if (V_flag)
        Redimension/N=(0,14) root:TrapSingle:regions
        Print S_PythonError
        return -1
    endif
    nextID = meta[5]
    targetID = meta[1]
    Wave singleRegions = root:TrapSingle:regions
    Redimension/N=(DimSize(regions, 0),14) singleRegions
    singleRegions = regions[p][q]
    if (meta[2] == -1)
        Print "Tracked target disappeared."
        return -2
    endif
    if (meta[2] == -2)
        Print "Tracked target match is new or ambiguous."
        return -3
    endif
    Wave stats = root:TrapSingle:stats
    stats[0] = meta[0]
    return meta[0]
End

Function TrapImage_ResetDetections()
    Redimension/N=(0,14) root:TrapAnalysis:regions
    Redimension/N=(0,14) root:TrapAnalysis:previous
    Redimension/N=(0,14) root:TrapSingle:regions
    Wave stats = root:TrapSingle:stats
    Wave meta = root:TrapAnalysis:meta
    stats = 0
    meta = NaN
    meta[0] = 0
    meta[1] = 0
    meta[2] = 0
    meta[5] = 1
    NVAR nextID = root:TrapAnalysis:nextID
    NVAR targetID = root:TrapAnalysis:targetID
    nextID = 1
    targetID = 0
    Print "Particle detections and tracking history cleared."
End

// Camera-owned myImageWave and mySequenceWave are deliberately not deleted.
Function TrapImage_ClearWorkingImages()
    NVAR backgroundReady = root:TrapSingle:backgroundReady
    NVAR topImageReady = root:TrapSingle:topImageReady
    backgroundReady = 0
    topImageReady = 0
    Wave/Z background = root:TrapSingle:backgroundImage
    if (WaveExists(background))
        KillWaves/Z root:TrapSingle:backgroundImage
        Wave/Z remainingBackground = root:TrapSingle:backgroundImage
        if (WaveExists(remainingBackground))
            return -1
        endif
    endif
    Wave/Z top = root:TrapSingle:lastTopImage
    if (WaveExists(top))
        KillWaves/Z root:TrapSingle:lastTopImage
        Wave/Z remainingTop = root:TrapSingle:lastTopImage
        if (WaveExists(remainingTop))
            return -1
        endif
    endif
    Wave difference = root:TrapSingle:subtractedTopImage
    Redimension/N=(1,1) difference
    difference = NaN
    return 0
End

Function TrapImage_DeleteSideImage(cycle)
    Variable cycle
    String imagePath
    sprintf imagePath, "root:TrapSingle:side_%04d", cycle
    Wave/Z image = $imagePath
    if (!WaveExists(image))
        return 0
    endif
    KillWaves/Z $imagePath
    Wave/Z remaining = $imagePath
    if (WaveExists(remaining))
        Printf "Could not delete saved image %s.\r", imagePath
        return -1
    endif
    return 0
End

Function TrapImage_DeleteAllSideImages()
    DFREF folder = root:TrapSingle
    String names = WaveList("side_*", ";", "", folder)
    Variable i, cycle
    String name, expected
    for (i = 0; i < ItemsInList(names); i += 1)
        name = StringFromList(i, names)
        cycle = str2num(name[5, Inf])
        if (numtype(cycle) != 0 || cycle < 0 || cycle != trunc(cycle))
            continue
        endif
        sprintf expected, "side_%04d", cycle
        if (CmpStr(name, expected) == 0)
            if (TrapImage_DeleteSideImage(cycle) < 0)
                return -1
            endif
        endif
    endfor
    return 0
End

// Save the last displayed (background-subtracted) top-camera image before switching cameras.
Function TrapImage_SaveTopImage()
    Wave/Z top = root:TrapSingle:subtractedTopImage
    NVAR topImageReady = root:TrapSingle:topImageReady
    if (!topImageReady || !WaveExists(top) || WaveDims(top) != 2)
        Print "No processed top-camera image to save."
        return -1
    endif
    Duplicate/O top, root:TrapSingle:lastTopImage
    return 0
End

// Preserve the raw side image; never run the top-camera detector on it.
Function TrapImage_SideImageExists(cycle)
    Variable cycle
    String imagePath
    sprintf imagePath, "root:TrapSingle:side_%04d", cycle
    Wave/Z existing = $imagePath
    return WaveExists(existing)
End

Function TrapImage_SaveSideImage(cycle)
    Variable cycle
    Wave/Z side = root:myImageWave
    if (!WaveExists(side) || WaveDims(side) != 2)
        Print "No 2D side-camera image."
        return -1
    endif
    String imagePath
    sprintf imagePath, "root:TrapSingle:side_%04d", cycle
    if (TrapImage_SideImageExists(cycle))
        Print "Side image already exists; choose a new index."
        return -1
    endif
    Duplicate/O side, $imagePath
    Printf "Saved side image: %s\r", imagePath
    return 0
End
