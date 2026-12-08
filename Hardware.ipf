#pragma TextEncoding = "UTF-8"
#pragma rtGlobals=3				// Use modern global access method and strict wave access
#pragma DefaultTab={3,20,4}		// Set default tab width in Igor Pro 9 and later


Function loadSideCam()
	MMC_Reset
	MMI_reset
	
	MMC_LoadDevice "camera1", "SpinnakerC", "Blackfly S BFS-U3-120S4C";
	
	MMC_SetProperty /FREE /S="26192254" "camera1", "Serial Number";
	
	MMC_InitializeDevice "camera1";
	MMC_SetCameraDevice "camera1";
End

Function loadTopCam()
	MMC_Reset
	MMI_reset
	
	MMC_LoadDevice "camera1", "SpinnakerC", "Blackfly S BFS-U3-16S2M";
	
	MMC_SetProperty /FREE /S="21277587" "camera1", "Serial Number";
	
	MMC_InitializeDevice "camera1";
	MMC_SetCameraDevice "camera1";
End


Function takeone()
	// Create/overwrite the wave
	Make/O myImageWave
	
	// rtGlobals=3 requires you to explicitly declare this as a wave reference 
	// before passing it to the Micro-Manager XOP
	Wave myImageWave = $"myImageWave"
	
	MMI_BindImageWave myImageWave
	MMC_SnapImage
End

Function streamStart()
	Make/O mySequenceWave
	Wave mySequenceWave = $"mySequenceWave"
	
	MMI_BindSequenceWave mySequenceWave
	MMC_StartSequenceAcquisition 
End

Function streamStop()
	MMC_StopSequenceAcquisition
End

// One valve-and-shaker pulse. The Arduino controls pulse timing.
// A pre-shake runs before the first load and before each sixth load.
Function loadPart([durationMs])
    Variable durationMs
    if (ParamIsDefault(durationMs))
        durationMs = 200
    endif
    // At 30 Hz, a valshake pulse needs at least one full period.
    if (numtype(durationMs) != 0 || durationMs < 34 || durationMs > 4000000 || durationMs != round(durationMs))
        Print "Load duration must be a whole number of milliseconds between 34 and 4000000."
        return -1
    endif

    NVAR/Z savedAttempts = root:loadPartAttempts
    if (!NVAR_Exists(savedAttempts))
        Variable/G root:loadPartAttempts = 0
    endif
    NVAR attempts = root:loadPartAttempts

    if (mod(attempts, 5) == 0)
        shakePart()
        Sleep/S 3
    endif

    String command
    sprintf command, "valshake:m%d,f30\n", durationMs
    VDTOperationsPort2 COM5
    VDT2 killio
    VDTWrite2 /P=COM5 command
    attempts += 1
End

// The COM5 controller times this actuation; do not sleep for duration here.
// Returns 0 after the serial write, not after an acknowledgement.
Function shakePart()

    VDTOperationsPort2 COM5
    VDT2 killio
    VDTWrite2 /P = COM5 "shake:30,3\n"
End

Function setV2(voltage)
	Variable voltage
	String cmd, response = ""
	
	if (voltage < 0 || voltage > 300)
		Printf "Error: Requested voltage (%g V) is out of bounds!\r", voltage
		return 0 
	endif
	
	Variable vInt = round(voltage * 100)
	String vStr
	sprintf vStr, "%05d", vInt 
	
	cmd = "<01" + vStr + "0000>\r\n"
	
	VDTOperationsPort2 COM4
	VDT2 killio
	VDTWrite2 /P = COM4 cmd
	
	// CATCH THE ACKNOWLEDGMENT
	// Read the "<11OK0000000>" reply so it doesn't pollute the buffer for the next command!
	// /Q suppresses errors if the machine is off, /O=0.5 gives it half a second to reply.
	VDTRead2 /P = COM4 /Q /T=">" response 
End

Function getV2()
	// The query voltage command exactly as specified in the manual
	String cmd = "<02012200000>\r\n" 
	String response = ""
	Variable voltage = NaN
	
	VDTOperationsPort2 COM4
	// 1. Clear the hardware buffer and send the query
	VDT2 killio
	VDTWrite2 /P = COM4 cmd
	
	// 2. Read the response. 
	// /O=1.5 gives it a 1.5-second timeout so your script won't freeze if the machine is off.
	// /T=">" tells Igor to stop listening the exact millisecond the closing bracket arrives.
	VDTRead2 /P = COM4 /O=1.5 /T=">" response
	
	// 3. Ensure we actually received a valid data frame
	Variable startIndex = strsearch(response, "<", 0)
	if (startIndex < 0 || strlen(response) < startIndex + 8)
		Printf "Error: Incomplete or missing response from power supply: '%s'\r", response
		return NaN
	endif
	
	// Optional: You can read the CV/CC state here if you ever need it for a safety check
	// String stateChar = response[startIndex + 1] // '1' = CV mode, 'C' = CC mode
	
	// 4. Extract the 5 digits containing the voltage data (Indices 3 through 7)
	// Example: "<12004580000>" -> extracts "00458"
	String vStr = response[startIndex + 3, startIndex + 7]
	Variable vRaw = str2num(vStr)
	
	if (numtype(vRaw) != 0)
		Printf "Error: Could not parse voltage data from string: '%s'\r", vStr
		return NaN
	endif
	
	// 5. Convert from 10mV integer steps to actual Volts
	voltage = vRaw / 100.0
	
	//Printf "Hardware reports voltage: %g V\r", voltage
	return voltage
End

Function VoltageSlider_Proc(S_Struct) : SliderControl
	STRUCT WMSliderAction &S_Struct
	
	// Use bitwise AND to check if Bit 0 (value set) is active.
	// This works whether eventCode is 1, 5, or 9.
	if (S_Struct.eventCode & 1)
		setV2(S_Struct.curval)
	endif
	
	return 0
End

Function CreateVoltagePanel()
	DoWindow /F VoltageControlWindow
	if (V_Flag != 0)
		return 0 // Window already exists
	endif
	
	// Fetch the current voltage to sync the slider on startup
	Variable initialV = getV2()
	
	NewPanel /W=(150, 150, 600, 300) /N=VoltageControlWindow /K=1 as "Voltage Controller"
	
	// Build the horizontal slider
	Slider V_Slider, pos={40, 60}, size={350, 50}, vert=0
	Slider V_Slider, limits={0, 300, 1}, ticks=31, live=0
	
	// Set the initial value and bind the procedure
	Slider V_Slider, value=initialV, proc=VoltageSlider_Proc
	Slider V_Slider, help={"Drag to set the power supply voltage (0-300V)"}
	
	SetDrawEnv fsize= 14
	DrawText 40, 40, "Set Power Supply Voltage (V)"
End


Function checkSideCamSettings()
	String camName = "camera1" 
	
	// Check if the device is actually loaded first to prevent errors
	// (Optional, but good practice)
	
	Variable currentExp = MMC_GetExposure(camName)
	Variable currentGain = MMC_GetPropertyNumeric(camName, "Gain")
	
	Print "--- Current Side Cam Settings ---"
	Printf "Exposure : %g\r", currentExp
	Printf "Gain     : %g\r", currentGain
	Print "---------------------------------"
End

// The function now takes a numeric input called 'reqFreq' (requested frequency)

Function SetC1Frequency(reqFreq)
    Variable reqFreq

    Variable defaultRM, mySession, status
    String myResourceName = "USB0::0xF4EC::0x1103::SDG1XDDQ7R4113::INSTR"
    String cmdString = ""

    // Validate frequency.
    if (numtype(reqFreq) != 0 || reqFreq <= 0)
        Print "Invalid requested frequency."
        return -1
    endif

    // 1. Open VISA Resource Manager.
    status = viOpenDefaultRM(defaultRM)

    if (status < 0)
        Printf "Failed to open VISA Resource Manager: %g\r", status
        return -1
    endif

    // 2. Connect to Siglent.
    status = viOpen(defaultRM, myResourceName, 0, 0, mySession)

    if (status < 0)
        Printf "Failed to open instrument: %g\r", status
        viClose(defaultRM)
        return -1
    endif

    // 3. Construct SCPI command.
    sprintf cmdString, "C1:BSWV FRQ,%f\n", reqFreq

    // 4. Send frequency command.
    VISAWrite mySession, cmdString
    status = V_status

    // 5. Always close VISA sessions.
    viClose(mySession)
    viClose(defaultRM)

    // 6. Report result.
    if (status < 0)
        Printf "Failed to set Channel 1 frequency: %g\r", status
        return -1
    endif

    Printf "Channel 1 frequency set to: %g Hz\r", reqFreq

    return 0
End


// ======================================================
// Siglent SDG1032X USB/VISA control
// ======================================================

// Open the VISA connection
Function SDG_ConnectFixed()
    Variable rm = 0, inst = 0
    Variable status

    String resource = "USB0::0xF4EC::0x1102::SDG2XFBD7R4888::INSTR"

    status = viOpenDefaultRM(rm)
    if (status < 0)
        Printf "Failed to open VISA manager: %d\r", status
        return status
    endif

    status = viOpen(rm, resource, 0, 3000, inst)
    if (status < 0)
        Printf "Failed to open Siglent: %d\r", status
        viClose(rm)
        return status
    endif

    // Save handles for subsequent function calls
    Variable/G root:gSDG_RM = rm
    Variable/G root:gSDG_Inst = inst

    Print "Siglent SDG1032X connected."
    return 0
End


// Send one SCPI command
Function SDG_Send(cmd)
    String cmd

    NVAR inst = root:gSDG_Inst

    if (inst == 0)
        Print "Siglent is not connected."
        return -1
    endif

    String message = cmd + "\n"
    Variable written = 0

    Variable status = viWrite(inst, message, strlen(message), written)

    if (status < 0)
        Printf "VISA write error: %d\r", status
        return status
    endif

    if (written != strlen(message))
        Print "Incomplete VISA write."
        return -1
    endif

    return 0
End


// Initialize channel 1 for DC output
Function SDG_InitDC()
    Variable status

    status = SDG_Send("C1:OUTP OFF")
    if (status < 0)
        return status
    endif

    status = SDG_Send("C1:OUTP LOAD,HZ")
    if (status < 0)
        return status
    endif

    status = SDG_Send("C1:OUTP PLRT,NOR")
    if (status < 0)
        return status
    endif

    status = SDG_Send("C1:BSWV WVTP,DC")
    if (status < 0)
        return status
    endif

    status = SDG_Send("C1:BSWV OFST,0")
    if (status < 0)
        return status
    endif

    return SDG_Send("C1:OUTP ON")
End


// Update DC voltage without toggling output
// Range: -10 V to +10 V into HiZ
Function SDG_SetDC(voltage)
    Variable voltage
	voltage=voltage/125
    if (numtype(voltage) != 0)
        Print "Voltage must be finite."
        return -1
    endif

    if (voltage < -10 || voltage > 10)
        Print "Voltage must be between -10 and +10 V."
        return -1
    endif

    String cmd
    sprintf cmd, "C1:BSWV OFST,%.6f", voltage

    return SDG_Send(cmd)
End


// Disable output and close connection
Function SDG_Close()
    NVAR inst = root:gSDG_Inst
    NVAR rm = root:gSDG_RM

    if (inst != 0)
        SDG_Send("C1:OUTP OFF")
        viClose(inst)
        inst = 0
    endif

    if (rm != 0)
        viClose(rm)
        rm = 0
    endif

    Print "Siglent disconnected."
    
    
End



// Discover all Siglent USB instruments.
// Returns a semicolon-separated list of VISA addresses.
Function/S SDG_FindSiglent()
    Variable rm = 0, findList = 0
    Variable count = 0, status, i
    String resource = ""
    String devices = ""

    status = viOpenDefaultRM(rm)
    if (status < 0)
        Print "Unable to open VISA resource manager."
        return ""
    endif

    // Search all USB instrument resources
    status = viFindRsrc(rm, "USB?*INSTR", findList, count, resource)

    if (status >= 0)
        for (i = 0; i < count; i += 1)

            // Filter by Siglent vendor ID
            if (strsearch(LowerStr(resource), "::0xf4ec::", 0) >= 0)
                devices += resource + ";"
                Printf "Found Siglent: %s\r", resource
            endif

            if (i < count - 1)
                status = viFindNext(findList, resource)
                if (status < 0)
                    break
                endif
            endif
        endfor
    endif

    if (findList != 0)
        viClose(findList)
    endif
    viClose(rm)

    return devices
End


// Connect to a discovered Siglent.
// serial = "" selects automatically if exactly one exists.
// Otherwise provide the instrument serial number.
Function SDG_Connect(serial)
    String serial

    String devices = SDG_FindSiglent()
    String matches = ""
    String resource
    Variable i, n

    n = ItemsInList(devices)

    for (i = 0; i < n; i += 1)
        resource = StringFromList(i, devices)

        if (strlen(serial) == 0 || strsearch(resource, serial, 0) >= 0)
            matches += resource + ";"
        endif
    endfor

    if (ItemsInList(matches) != 1)
        Print "Expected exactly one matching Siglent instrument."
        Print "Specify a serial number if multiple devices exist."
        return -1
    endif

    resource = StringFromList(0, matches)

    Variable rm = 0, inst = 0
    Variable status, written = 0, received = 0
    String cmd = "*IDN?\n"
    String response = ""

    status = viOpenDefaultRM(rm)
    if (status < 0)
        return status
    endif

    status = viOpen(rm, resource, 0, 3000, inst)
    if (status < 0)
        viClose(rm)
        return status
    endif

//    // Set communication timeout to 1 second
//    viSetAttribute(inst, VI_ATTR_TMO_VALUE, 1000)

    // Verify instrument identity
    status = viWrite(inst, cmd, strlen(cmd), written)
    if (status >= 0 && written == strlen(cmd))
        status = viRead(inst, response, 256, received)
    else
        status = -1
    endif

    if (status < 0 || strsearch(LowerStr(response), "siglent", 0) < 0)
        Print "Failed to identify the Siglent instrument."
        viClose(inst)
        viClose(rm)
        return -1
    endif

    // Save handles for the DC control functions
    Variable/G root:gSDG_RM = rm
    Variable/G root:gSDG_Inst = inst
    String/G root:gSDG_Resource = resource

    Printf "Connected to: %s\r", response
    Printf "Resource: %s\r", resource

    return 0
End

Function SDG_SetFrequency(freqHz)
    Variable freqHz

    if (numtype(freqHz) != 0 || freqHz <= 0)
        Print "Frequency must be a positive finite number."
        return -1
    endif

    String cmd
    Variable status

    // Set Channel 1 frequency
    sprintf cmd, "C1:BSWV FRQ,%.9f", freqHz
    status = SDG_Send(cmd)
    if (status < 0)
        Print "Failed to set Channel 1 frequency."
        return status
    endif

    // Set Channel 2 frequency
    sprintf cmd, "C2:BSWV FRQ,%.9f", freqHz
    status = SDG_Send(cmd)
    if (status < 0)
        Print "Failed to set Channel 2 frequency."
        return status
    endif

    Printf "Both channels set to %g Hz\r", freqHz

    return 0
End





Function StreamButtonProc(ba) : ButtonControl
    STRUCT WMButtonAction &ba

    if (ba.eventCode == 2)
        if (CmpStr(ba.ctrlName, "PlayButton") == 0)
            streamStart()
        elseif (CmpStr(ba.ctrlName, "PauseButton") == 0)
            streamStop()
        endif
    endif

    return 0
End


Function CreateStreamPanel()
    DoWindow/F StreamControlPanel
    if (V_Flag != 0)
        return 0
    endif

    NewPanel /W=(200,200,440,300) /N=StreamControlPanel /K=1 as "Camera Stream Control"

    Button PlayButton, pos={20,25}, size={90,40}
    Button PlayButton, title="Play", proc=StreamButtonProc
    Button PlayButton, fColor=(0,45000,0)

    Button PauseButton, pos={130,25}, size={90,40}
    Button PauseButton, title="Pause", proc=StreamButtonProc
    Button PauseButton, fColor=(55000,15000,15000)
End
