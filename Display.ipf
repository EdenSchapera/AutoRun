#pragma TextEncoding = "UTF-8"
#pragma rtGlobals=3

// Windows, overlays, and balance plots for ExperimentControl.ipf.
// Python detection and tracking live in ImageProcessing.ipf.

Function TrapDisplay_Init()
    Make/O/D/N=(1,1) root:TrapSingle:displayImage
    Make/O/D/N=(1,1) root:TrapSingle:liveRawPreview
    Make/O/D/N=(1,1) root:TrapSingle:livePreview
    Make/O/D/N=(1,1) root:TrapSingle:backgroundPreview
    Make/O/D/N=(1,1) root:TrapSingle:calibrationPeakPreview
    Wave difference = root:TrapSingle:livePreview
    difference = NaN
    Make/O/D/N=(0) root:TrapSingle:redX, root:TrapSingle:redY
    Make/O/D/N=(0) root:TrapSingle:greenX, root:TrapSingle:greenY
    Make/O/D/N=(0) root:TrapSingle:grayX, root:TrapSingle:grayY
    Make/O/D/N=6 root:TrapSingle:killX, root:TrapSingle:killY
    Wave killX = root:TrapSingle:killX
    Wave killY = root:TrapSingle:killY
    killX = NaN
    killY = NaN
    Make/O/D/N=6 root:TrapSingle:roiX, root:TrapSingle:roiY
    Make/O/D/N=(0) root:TrapSingle:voltageX, root:TrapSingle:lengthY
    Make/O/D/N=1 root:TrapSingle:bestX, root:TrapSingle:bestY
    Wave bx = root:TrapSingle:bestX
    Wave by = root:TrapSingle:bestY
    bx[0] = NaN
    by[0] = NaN
    DoWindow/K TrapSingleView
    DoWindow/K TrapSingleBalance
    DoWindow/K TrapSingleSide
    DoWindow/K TrapSingleLive
    DoWindow/K TrapSingleLiveSubtracted
    DoWindow/K TrapSingleBackground
    DoWindow/K TrapSingleCalibrationPeak
    TrapDisplay_RefreshBackground()
    TrapDisplay_RefreshCalibrationPeak()
End

// Both previews read one sequence wave; neither touches the analysis input.
Function TrapDisplay_RefreshLive()
    Wave/Z sequence = root:mySequenceWave
    if (!WaveExists(sequence) || WaveDims(sequence) != 2 || DimSize(sequence, 0) < 2 || DimSize(sequence, 1) < 2)
        return 0
    endif
    Wave rawPreview = root:TrapSingle:liveRawPreview
    Wave difference = root:TrapSingle:livePreview
    Redimension/N=(DimSize(sequence, 0), DimSize(sequence, 1)) rawPreview, difference
    rawPreview = sequence[p][q]
    NVAR backgroundReady = root:TrapSingle:backgroundReady
    Wave/Z background = root:TrapSingle:backgroundImage
    if (backgroundReady && WaveExists(background) && WaveDims(background) == 2 && DimSize(background, 0) == DimSize(sequence, 0) && DimSize(background, 1) == DimSize(sequence, 1))
        difference = sequence[p][q] - background[p][q]
    else
        difference = NaN
    endif
    return 0
End

// Keep the background view bound to a stable wave across repeated captures.
Function TrapDisplay_RefreshBackground()
    Wave preview = root:TrapSingle:backgroundPreview
    Wave/Z background = root:TrapSingle:backgroundImage
    if (!WaveExists(background) || WaveDims(background) != 2)
        Redimension/N=(1,1) preview
        preview = NaN
        return 0
    endif
    Redimension/N=(DimSize(background, 0), DimSize(background, 1)) preview
    preview = background[p][q]
    DoUpdate
    return 0
End

Function TrapDisplay_ShowBackground()
    TrapDisplay_RefreshBackground()
    DoWindow TrapSingleBackground
    if (!V_flag)
        NewImage/N=TrapSingleBackground root:TrapSingle:backgroundPreview
    endif
    DoUpdate
    return 0
End

// This is a composite of per-pixel maxima, not one particular camera frame.
Function TrapDisplay_RefreshCalibrationPeak()
    Wave preview = root:TrapSingle:calibrationPeakPreview
    NVAR diagnosticReady = root:TrapSingle:calibrationDiagnosticReady
    Wave/Z peak = root:TrapSingle:calibrationPeakResidual
    if (!diagnosticReady || !WaveExists(peak) || WaveDims(peak) != 2)
        Redimension/N=(1,1) preview
        preview = NaN
        DoUpdate
        return 0
    endif
    Redimension/N=(DimSize(peak, 0), DimSize(peak, 1)) preview
    preview = peak[p][q]
    DoUpdate
    return 0
End

Function TrapDisplay_ShowCalibrationPeak()
    NVAR diagnosticReady = root:TrapSingle:calibrationDiagnosticReady
    if (!diagnosticReady)
        Print "No successful background calibration diagnostic is available."
        return -1
    endif
    TrapDisplay_RefreshCalibrationPeak()
    DoWindow TrapSingleCalibrationPeak
    if (!V_flag)
        NewImage/N=TrapSingleCalibrationPeak root:TrapSingle:calibrationPeakPreview
    endif
    Wave info = root:TrapSingle:calibrationPeakInfo
    Printf "Calibration peak: %g at (x=%d, y=%d), frame %d (1-based).\r", info[3], info[0], info[1], info[2]
    DoUpdate
    return 0
End

// Clear run-specific previews and overlays without reopening any windows.
Function TrapDisplay_ClearRunViews()
    Wave image = root:TrapSingle:displayImage
    Wave raw = root:TrapSingle:liveRawPreview
    Wave difference = root:TrapSingle:livePreview
    Redimension/N=(1,1) image, raw, difference
    image = NaN
    raw = NaN
    difference = NaN
    Wave/Z side = root:TrapSingle:sideDisplay
    if (WaveExists(side))
        Redimension/N=(1,1) side
        side = 0
    endif
    Redimension/N=(0) root:TrapSingle:redX, root:TrapSingle:redY
    Redimension/N=(0) root:TrapSingle:greenX, root:TrapSingle:greenY
    Redimension/N=(0) root:TrapSingle:grayX, root:TrapSingle:grayY
    Wave killX = root:TrapSingle:killX
    Wave killY = root:TrapSingle:killY
    killX = NaN
    killY = NaN
    Redimension/N=(0) root:TrapSingle:voltageX, root:TrapSingle:lengthY
    Wave bx = root:TrapSingle:bestX
    Wave by = root:TrapSingle:bestY
    bx[0] = NaN
    by[0] = NaN
    Wave roiX = root:TrapSingle:roiX
    Wave roiY = root:TrapSingle:roiY
    roiX = NaN
    roiY = NaN
    TrapDisplay_RefreshBackground()
    DoUpdate
    return 0
End

Function TrapDisplay_DrawLive()
    TrapDisplay_RefreshLive()
    DoUpdate
    return 0
End

Function TrapDisplay_LiveTask(s)
    STRUCT WMBackgroundStruct &s
    TrapDisplay_RefreshLive()
    return 0
End

Function TrapDisplay_StartLive()
    DoWindow TrapSingleLive
    if (!V_flag)
        NewImage/N=TrapSingleLive root:TrapSingle:liveRawPreview
    endif
    DoWindow TrapSingleLiveSubtracted
    if (!V_flag)
        NewImage/N=TrapSingleLiveSubtracted root:TrapSingle:livePreview
    endif
    CtrlNamedBackground TrapSingleLiveTask, period=12, proc=TrapDisplay_LiveTask
    CtrlNamedBackground TrapSingleLiveTask, start
    return 0
End

// Stop preview updates without closing either window during an analysis snap.
Function TrapDisplay_PauseLive()
    CtrlNamedBackground TrapSingleLiveTask, stop
    return 0
End

Function TrapDisplay_CloseLiveWindows()
    DoWindow/K TrapSingleLive
    DoWindow/K TrapSingleLiveSubtracted
    return 0
End

Function TrapDisplay_StopLive()
    TrapDisplay_PauseLive()
    TrapDisplay_CloseLiveWindows()
    return 0
End

// Keep traces bound to persistent waves: takeone() overwrites myImageWave.
Function TrapDisplay_UpdateView(tracked)
    Variable tracked
    Wave/Z image = root:TrapSingle:subtractedTopImage
    if (!WaveExists(image) || WaveDims(image) != 2)
        Print "No 2D top-camera image to display."
        return -1
    endif
    Wave preview = root:TrapSingle:displayImage
    Redimension/N=(DimSize(image, 0), DimSize(image, 1)) preview
    preview = image[p][q]
    Wave regions = root:TrapSingle:regions
    Wave stats = root:TrapSingle:stats
    Wave redX = root:TrapSingle:redX
    Wave redY = root:TrapSingle:redY
    Wave greenX = root:TrapSingle:greenX
    Wave greenY = root:TrapSingle:greenY
    Wave grayX = root:TrapSingle:grayX
    Wave grayY = root:TrapSingle:grayY
    Wave killX = root:TrapSingle:killX
    Wave killY = root:TrapSingle:killY
    Wave roiX = root:TrapSingle:roiX
    Wave roiY = root:TrapSingle:roiY
    Wave meta = root:TrapAnalysis:meta
    NVAR noiseID = root:TrapSingle:balanceNoiseID
    Variable n = DimSize(regions, 0), i, j, isTarget = 0, target = 0, noiseVisible = 0
    if (tracked)
        if (meta[2] == 1)
            target = meta[1]
        endif
    endif
    Redimension/N=(6*n) redX, redY, greenX, greenY, grayX, grayY
    redX = NaN
    redY = NaN
    greenX = NaN
    greenY = NaN
    grayX = NaN
    grayY = NaN
    killX = NaN
    killY = NaN
    for (i = 0; i < n; i += 1)
        j = 6*i
        isTarget = tracked && target > 0 && regions[i][1] == target
        if (isTarget)
            greenX[j] = regions[i][2]
            greenY[j] = regions[i][3]
            greenX[j+1] = regions[i][4]
            greenY[j+1] = regions[i][3]
            greenX[j+2] = regions[i][4]
            greenY[j+2] = regions[i][5]
            greenX[j+3] = regions[i][2]
            greenY[j+3] = regions[i][5]
            greenX[j+4] = regions[i][2]
            greenY[j+4] = regions[i][3]
        elseif (tracked && target > 0 && noiseID > 0 && regions[i][1] == noiseID)
            grayX[j] = regions[i][2]
            grayY[j] = regions[i][3]
            grayX[j+1] = regions[i][4]
            grayY[j+1] = regions[i][3]
            grayX[j+2] = regions[i][4]
            grayY[j+2] = regions[i][5]
            grayX[j+3] = regions[i][2]
            grayY[j+3] = regions[i][5]
            grayX[j+4] = regions[i][2]
            grayY[j+4] = regions[i][3]
            noiseVisible = 1
        else
            redX[j] = regions[i][2]
            redY[j] = regions[i][3]
            redX[j+1] = regions[i][4]
            redY[j+1] = regions[i][3]
            redX[j+2] = regions[i][4]
            redY[j+2] = regions[i][5]
            redX[j+3] = regions[i][2]
            redY[j+3] = regions[i][5]
            redX[j+4] = regions[i][2]
            redY[j+4] = regions[i][3]
        endif
    endfor
    if (noiseVisible)
        if (numtype(meta[7]) == 0)
            killX = {meta[7]-150, meta[7]-150, NaN, meta[7]+150, meta[7]+150, NaN}
            killY = {0, DimSize(image, 1)-1, NaN, 0, DimSize(image, 1)-1, NaN}
        endif
    endif
    roiX = NaN
    roiY = NaN
    if (stats[2] != 0)
        Variable ymin = min(max(stats[3], 0), DimSize(image, 1))
        Variable ymax = min(max(stats[4], 0), DimSize(image, 1))
        roiX = {0, DimSize(image, 0)-1, NaN, 0, DimSize(image, 0)-1, NaN}
        roiY = {ymin, ymin, NaN, ymax, ymax, NaN}
    endif
    DoWindow TrapSingleView
    if (!V_flag)
        NewImage/N=TrapSingleView preview
        AppendToGraph/W=TrapSingleView/T=top redY vs redX
        AppendToGraph/W=TrapSingleView/T=top greenY vs greenX
        AppendToGraph/W=TrapSingleView/T=top grayY vs grayX
        AppendToGraph/W=TrapSingleView/T=top killY vs killX
        AppendToGraph/W=TrapSingleView/T=top roiY vs roiX
        ModifyGraph/W=TrapSingleView rgb(redY)=(65535,0,0), rgb(greenY)=(0,65535,0)
        ModifyGraph/W=TrapSingleView rgb(grayY)=(30000,30000,30000), rgb(killY)=(65535,35000,0)
        ModifyGraph/W=TrapSingleView rgb(roiY)=(0,45000,65535)
        ModifyGraph/W=TrapSingleView lsize(redY)=2, lsize(greenY)=2, lsize(grayY)=2
        ModifyGraph/W=TrapSingleView lstyle(killY)=3
        ModifyGraph/W=TrapSingleView lstyle(roiY)=3
    endif
    DoUpdate
    return 0
End

Function TrapDisplay_FocusView()
    DoWindow/F TrapSingleView
    DoUpdate
    return 0
End

Function TrapDisplay_ResetBalanceGraph()
    Redimension/N=(0) root:TrapSingle:voltageX, root:TrapSingle:lengthY
    Wave bx = root:TrapSingle:bestX
    Wave by = root:TrapSingle:bestY
    bx[0] = NaN
    by[0] = NaN
    TrapDisplay_ShowBalanceGraph()
    DoUpdate
End

Function TrapDisplay_ShowBalanceGraph()
    DoWindow TrapSingleBalance
    if (!V_flag)
        Wave vx = root:TrapSingle:voltageX
        Wave ly = root:TrapSingle:lengthY
        Wave bx = root:TrapSingle:bestX
        Wave by = root:TrapSingle:bestY
        Display/N=TrapSingleBalance ly vs vx
        AppendToGraph/W=TrapSingleBalance by vs bx
        ModifyGraph/W=TrapSingleBalance mode(lengthY)=3, marker(lengthY)=19
        ModifyGraph/W=TrapSingleBalance mode(bestY)=3, marker(bestY)=8
        ModifyGraph/W=TrapSingleBalance rgb(bestY)=(0,50000,0)
        Label/W=TrapSingleBalance bottom "Voltage (V)"
        Label/W=TrapSingleBalance left "Mean streak diagonal (px)"
    endif
End

Function TrapDisplay_AddBalancePoint(voltage, diagonal)
    Variable voltage, diagonal
    Wave vx = root:TrapSingle:voltageX
    Wave ly = root:TrapSingle:lengthY
    Variable row = numpnts(vx)
    Redimension/N=(row+1) vx, ly
    vx[row] = voltage
    ly[row] = diagonal
    DoUpdate
End

Function TrapDisplay_MarkLatestBest(diagonal)
    Variable diagonal
    Wave vx = root:TrapSingle:voltageX
    Wave bx = root:TrapSingle:bestX
    Wave by = root:TrapSingle:bestY
    bx[0] = vx[numpnts(vx)-1]
    by[0] = diagonal
    DoUpdate
End

// Display the raw microscope image without detection or ROI overlays.
Function TrapDisplay_ShowSideImage(cycle)
    Variable cycle
    String imagePath
    sprintf imagePath, "root:TrapSingle:side_%04d", cycle
    Wave/Z side = $imagePath
    if (!WaveExists(side))
        Print "Saved side image not found."
        return -1
    endif
    Wave/Z preview = root:TrapSingle:sideDisplay
    if (!WaveExists(preview))
        Duplicate/O side, root:TrapSingle:sideDisplay
    else
        Redimension/N=(DimSize(side, 0), DimSize(side, 1)) preview
        preview = side[p][q]
    endif
    DoWindow TrapSingleSide
    if (!V_flag)
        NewImage/N=TrapSingleSide root:TrapSingle:sideDisplay
    endif
    DoUpdate
    return 0
End

Function TrapDisplay_SideWindowOpen()
    DoWindow TrapSingleSide
    return V_flag
End

Function TrapDisplay_CloseSideWindow()
    DoWindow/K TrapSingleSide
    return 0
End
