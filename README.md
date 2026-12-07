# Experiment Control

## Single-particle workflow

Open `ExperimentControl.pxp` in Igor and load **all three** procedure files:
`ExperimentControl.ipf`, `ImageProcessing.ipf`, and `Display.ipf`. Remove any
previously loaded `TrapPythonWorkflow.ipf` and `TrapSingleParticleWorkflow.ipf`
procedure windows before compiling to avoid duplicate functions, then save the
experiment. `ExperimentControl.ipf` owns the hardware workflow and manual
stages; `ImageProcessing.ipf` owns Python setup, detection, tracking, and image
waves; `Display.ipf` owns windows, overlays, and graphs. These files use the
existing camera, voltage, loader, and frequency functions embedded in the
packed experiment; the `.pxp` has not been edited directly.

`ExC_Init` requires Python **3.13** in `Pack/.venv`. Supply the absolute
Windows path to `Pack`. Restart Igor if it already activated a different Python
environment. Install `requirements-annotator.txt` in that environment.

Verify instrument output, cameras, safe frequencies, and voltage supply
manually. The existing `SetC1Frequency()` controls **channel 1 only**, including
the 60 Hz restoration and the dumps. **`ExC_Init()` now commands a destructive
2-second dump**, as do unsuccessful loading attempts, `ExC_DumpExplicit()`,
and balancing when a second particle enters the 150 px horizontal kill zone.
Confirm this matches the physical setup before running. The command returning
success does not physically prove that the trap is empty. Minimum frequencies
and the 2-second dump duration must be validated on the instrument.

Manual stages, in order:

```igorpro
ExC_Init("C:\path\to\Pack") // dumps, prepares top, calibrates; live stays off
ExC_StartLiveMonitor() // optional: explicitly enable live monitoring
ExC_ShowBackground()    // optional: view the latest empty-trap baseline
ExC_ShowCalibrationPeak() // optional: inspect the largest calibration residual
ExC_LoadUntilDetected()
ExC_IsolateUntilOne(40, 2)
ExC_BalanceUntilMinimum(100) // can dump if a second particle gets too close
ExC_SaveSideImage(1)
// Explicit end-of-cycle dump (2 s by default), then prepare top and recalibrate:
ExC_DumpExplicit()
ExC_StopLiveMonitor()  // optional: disable automatic monitoring on return
```

One-shot diagnostics: `ExC_CaptureDetection()` captures without
selecting a particle; `ExC_Restore60()` restores channel 1 to 60 Hz;
`ExC_SetFrequency(freq)` sets channel 1 manually;
`ExC_TestFrequency(freq)` takes three detection-only frames at a
requested frequency and restores 60 Hz;
`ExC_ConfirmSingleton()` confirms one particle at 60 Hz and starts
tracking; `ExC_CaptureTracked()` verifies another tracked frame; and
`ExC_MeasureAt(voltage, frames)` adds a mean-diagonal measurement to
the live voltage plot. Initialize first: `ExC_Init()` prepares the top camera,
commands a 2-second dump, averages empty-trap snaps over five seconds for
threshold calibration, and saves that average as the subtraction baseline.
It does not start live monitoring. `ExC_LoadUntilDetected()` requires the top
camera to be prepared; it will not switch cameras itself. After a side image,
`ExC_DumpExplicit()` returns to the top camera and recalibrates for the next
cycle. If you skip that dump, manually prepare the top camera before another
loading cycle. A successful preparation resumes monitoring if it was enabled.
Captures for analysis still require a saved background and calibration.
`ExC_CalibrateBackground([calibrationSeconds])` is also available for diagnostics when the top
camera is prepared and you have independently confirmed that the trap is empty;
it defaults to five seconds, accepts a positive finite duration, and does not
dump the trap itself. Both `ExC_DumpExplicit(seconds)` and
`ExC_RunCycles(..., dumpSeconds)` accept an optional non-default dump duration.
Manual side captures require a unique numeric
image index to avoid overwriting `root:TrapSingle:side_####`.
Workflow phase and last-commanded frequency are advisory: calling a stage out
of order prints a warning but still attempts it. Loading, however, requires
the top camera to be prepared so it cannot accidentally capture the side camera.
In particular, `ExC_DumpExplicit` can issue a dump without a saved side image;
check the instrument state before invoking it. Initialization, valid inputs,
available image/background data, and successful hardware operations are still
required. Warnings do not guarantee a meaningful measurement. If no processed
top-camera frame exists, side-image capture continues but no top image is saved.

`ExC_StartLiveMonitor()` opens two top-camera views from one Micro-Manager
sequence wave: `TrapSingleLive` always shows the raw feed, and
`TrapSingleLiveSubtracted` shows the signed current-frame-minus-background
feed (blank until a valid baseline exists). Analysis and background captures
use `takeone()`: if monitoring is on, the controller stops streaming, takes
the snap(s), then restarts streaming. A five-second averaged background
collection pauses the stream only once, rather than once per sample. The two live windows remain
open and hold their last frame during each snap, so no analysis frame relies on
the sequence wave's modification count.
`ExC_ShowBackground()` opens a separate `TrapSingleBackground` image of the
most recently saved raw baseline. It updates automatically on the next
background capture and can stay open while the live views pause for side-camera
operation. `ExC_ShowCalibrationPeak()` opens `TrapSingleCalibrationPeak`, a
per-pixel map of the largest blurred positive frame-minus-average residual
from the last successful threshold calibration; pixels outside the configured
ROI are blank. The Igor history and
`root:TrapSingle:calibrationPeakInfo` report the maximum's value, camera
`(x, y)` coordinate and **1-based calibration frame number**. This map
combines maxima from different frames; it is not a snapshot of the indicated
frame. The settings JSON also records `peak_xy` and `peak_frame_index` after
the next calibration. `ExC_StopLiveMonitor()` stops and closes both live views; analysis
continues using single-frame snaps. During camera switches, the views remain
open at their existing size and position, showing their last frame while
acquisition is stopped. The monitor preference survives a side-camera switch,
but not reinitialization: top-camera streaming stops before `loadSideCam()`
and restarts when `ExC_PrepareTop()` selects the top camera, either manually
or between automatic cycles. It does not start on return if the monitor was
off. Calling `ExC_Init()` again turns the monitor off and closes its views.
Igor background tasks refresh the
preview while idle, and the controller refreshes it during its waits; blocking
hardware calls can briefly freeze the window even if the camera keeps acquiring.
Repeated stream stop/start can lengthen the spacing between analysis frames;
validate capture timing, sequence-wave locking, and detection on the instrument.
The controller stops and releases the sequence binding and unlocks its
dedicated `mySequenceWave` after a failed live start or normal stop, then
releases/unlocks it before retrying the packed `streamStart()` helper, which
recreates that wave. If stopping acquisition itself fails, stop for manual
hardware review rather than unlocking a potentially active buffer. Failed live
starts disable the monitor preference so a later `ExC_PrepareTop()` does not
silently retry acquisition.

Reset commands (these do not change the physical trap voltage or frequency):

```igorpro
ExC_ResetState()       // only phase = READY and failure = ""
ExC_ResetRun()         // discard the current run's data and return to READY
ExC_ResetExperiment()  // discard all recorded runs and saved trap images
```

`ExC_ResetRun()` removes its logged row only when the controller recorded that
row for the current run and it is still the last row of `runLog`. It removes
side images saved during that run, resets detection/tracking and plots, and
clears the shared latest background and top image; it cannot restore those
overwritten waves from a prior run. A newer manual run therefore does not
delete an older automatic cycle's log row. Pre-existing log rows without run
ownership metadata are not guessed or deleted by `ExC_ResetRun()`.
`ExC_ResetExperiment()` additionally removes every `side_####` wave and empties
`runLog`; it stops live monitoring but leaves camera-owned `myImageWave` and
`mySequenceWave` intact. Both data resets leave the camera selection and
physical hardware outputs unchanged. Save any data you need before using them.

After a successful `ExC_Init()`, the full bounded-cycle entry point reuses the
same stages. Each cycle's dump returns to the top camera and recalibrates for
the next cycle; it does not reinitialize the experiment:

```igorpro
ExC_RunCycles(100, 1, 40, 2) // 2-second dump by default
ExC_RunCycles(100, 1, 40, 2, forceCycle=1) // retry failed cycles
```

By default, any failed stage stops for manual review. With `forceCycle=1`, the
controller commands a dump, discards only the failed run's data, prepares and
recalibrates the top camera, then restarts the same cycle from loading. A failure
before loading does not discard a previously completed cycle. Failed attempts
do not count toward `cycleLimit`, and there is no automatic retry limit; supervise
the instrument. If dumping, resetting, camera preparation, or calibration fails,
the controller stops for manual review instead of proceeding with uncertain
hardware state. `forceCycle` may be combined with a custom `dumpSeconds`.

The new `TrapSingleView` window refreshes the top-camera image, configured ROI
lines, and all detected boxes after each top-camera capture. Boxes are red
until the singleton target is confirmed; the confirmed target is green.
At the start of each loading cycle, the top camera refreshes its subtraction
background with a five-second average before any loader pulse. The averaged baseline is saved in
`root:TrapSingle:backgroundImage`; top-camera frames are analyzed and displayed
as signed `current - background` in `root:TrapSingle:subtractedTopImage`,
including isolation and balance frames. Each loading check takes three frames,
one second apart, and succeeds only if all three contain more than one
detected particle. Otherwise, the controller commands a 2-second dump,
averages a fresh background for five seconds, then shakes and pulses the loader. It makes up to
ten loader pulses; after an unsuccessful last pulse it dumps before stopping.
It never dumps after a successful loading check. Command success is not a
sensor-based confirmation of emptiness; review the saved background if physical
dumping is uncertain. Do not capture a background with particles still present.
`TrapSingleBalance` shows every measured mean bounding-box diagonal (pixels)
against the voltage readback, with the current best point marked. The side
camera has a separate raw-image window, without top-camera overlays.
During balancing, a second detection causes a return to the last confirmed
single-particle voltage, a two-second wait, and a diagnostic capture. If two
particles remain, the target must retain its track and a bounding-box diagonal
within 10% of its last single-particle value at that voltage. A second
diagnostic frame confirms the other particle's separate track. When it is more
than 150 px away horizontally, its box appears gray; two vertical lines at
target x ±150 px show the kill boundaries. Each subsequent balance frame
checks the original target and this separation. If the second particle enters
the 150 px zone, balancing commands a two-second trap dump and stops. A
transient second particle causes a bounded retry of the interrupted voltage;
missing or ambiguous tracks stop for manual review.
Detection-only frames do not assign track IDs. Isolation requires three
single-detection frames at a frequency and again after restoring 60 Hz; it
stops rather than balancing if the count changes. Each balance frame requires
an unambiguous, consistently tracked target. Without `forceCycle`,
all failure paths stop for manual review; check `root:TrapSingle:failure`, the
actual instrument frequency and voltage before continuing. The nine-column
`root:TrapSingle:runLog` stores cycle, initial count, isolation frequency,
best voltage, image flag, dump flag, loader attempts, final target ID, and
a flag for two tracked particles during minimization.
`ExC_DumpExplicit` is deliberately separate from the manual stages except for
the automatic balance safety dump described above. Older eight-column run logs
are expanded in place on initialization, with a zero in the new flag column.
Offline Python checks from `Pack`:
`.\.venv\Scripts\python.exe -m unittest discover -s tests -v`.

Detection settings remain in `config/detection_settings.json`, and tracking
settings in `config/tracking_settings.json`. `ImageProcessing.ipf` exchanges
Igor waves with `trap_bridge.py`; `root:TrapAnalysis:regions` and
`root:TrapAnalysis:meta` hold the tracked regions and target status.
Detection-only frames remain in `root:TrapSingle:regions` without track IDs.
Igor writes `calibrated_threshold` to the detection settings JSON after
averaging empty-trap frames over the requested interval (five seconds by
default). It subtracts the average from each sampled frame using signed values,
applies the configured Gaussian blur, and sets a fixed positive threshold above
the brightest positive residual in the configured ROI, with a small margin.
Only a running average, the per-pixel maximum blurred frame and its frame
indices are retained for the threshold diagnostic.
Both detection and tracking use this same value instead of recalculating a
threshold from each particle image. This within-window estimate is **not a
guarantee** against slower drift or other vibration patterns;
verify that known empty frames show no detections and faint real streaks remain
visible. Existing settings with two-frame (`separation_seconds`) metadata require
recalibration before detection. Changing the configured blur or ROI requires recalibration. Changing
camera exposure or gain also requires new calibration; the software does not
yet detect manual camera setting changes made by other Igor procedures.
The default JSON has no calibrated threshold until Igor runs calibration, so
standalone Python detection with the default settings will fail until then.
For unrelated offline TIFFs, supply a separate adaptive settings JSON.
The background-subtracted top image is saved as
`root:TrapSingle:lastTopImage` before switching to the side camera; side images
are saved raw as `root:TrapSingle:side_####` because the top-camera background
does not apply to them.
Save the experiment to preserve images and `root:TrapSingle:runLog` rows.

Compile the procedures in Igor and validate displays, camera switching, and
hardware response in a supervised run. Offline tests cannot compile IPFs or
verify camera orientation, VISA responses, or the voltage/frequency search.

## Existing packed-experiment procedures

`ExperimentControl.pxp` is an Igor Pro packed experiment for controlling and
measuring particles in an ion-trap experiment. It combines camera acquisition,
particle detection, voltage control, frequency control, and analysis of
particle streaks. Its original procedures and saved experiment state are
embedded in the `.pxp` file. The routines below describe those existing
procedures; they are not the `ExC_*` controller.

## Requirements and hardware

- Igor Pro with the Micro-Manager camera operations (`MMC_*` and `MMI_*`),
  serial operations (`VDT*`), and VISA operations used by the experiment.
- A supported FLIR Blackfly camera and its Micro-Manager Spinnaker adapter.
- A serial-controlled voltage supply on **COM4** and particle loader on
  **COM5**.
- For Siglent control, a VISA installation and a compatible USB-connected
  instrument.

Camera models and serial numbers, serial ports, and some VISA resource
addresses are hard-coded in the procedures. Check them against the actual
setup before running. The software controls real hardware; verify voltage,
frequency, and instrument settings before enabling outputs.

## Camera and particle loading

Open `ExperimentControl.pxp` in Igor Pro. The following functions are available
from the Igor command line:

| Function | Purpose |
| --- | --- |
| `loadSideCam()` / `loadTopCam()` | Reset Micro-Manager and initialize the selected camera as `camera1`. |
| `takeone()` | Capture a single image into `myImageWave`. |
| `streamStart()` / `streamStop()` | Start or stop sequence acquisition. |
| `CreateStreamPanel()` | Open a panel with play and pause controls. |
| `loadPart()` | Trigger the particle loader once. |
| `autoLoadPart()` | Repeat loading and image detection until an object is found or 20 attempts have been made. Returns 1 on detection and 0 at the limit. |
| `checkSideCamSettings()` | Print the current camera exposure and gain. |

`autoLoadPart()` makes at most 20 loading attempts per call.

## Voltage control and image analysis

`setV2(voltage)` commands the supply in volts, restricted to 0–300 V.
`getV2()` queries its voltage and returns `NaN` if the response cannot be
parsed. `CreateVoltagePanel()` opens a slider for manual control.

`streak(image, [blur])` detects bright objects by Gaussian-filtering the image,
then thresholding at the background mean plus five standard deviations. If
present, `root:M_BackgroundMask` defines the background region and
`root:M_ROIMask` restricts particle detection. The default blur parameter is 5.
Particle-analysis output waves contain object areas, bounds, and boundaries.
`bndry()` overlays a detected boundary on a graph.

The sweep and optimization routines estimate streak length from the diagonal
of the detected bounding box in **pixels**. This is an image measurement, not
a calibrated physical length. With multiple detected objects, the bounding
extrema can encompass more than one object.

`autoExposeParticle()` and `autoGainParticle()` adjust camera settings toward
approximately 85% of the camera's maximum pixel value. The experiment routines
call auto-gain; auto-exposure can be called separately.

## Running a measurement

After initializing the camera and hardware and confirming a particle is
visible, the automated measurement entry point is:

```igorpro
runParticleExperiment(100, "trial1")
```

Replace `100` with the desired starting supply voltage and `trial1` with a
unique trial name. The procedure:

1. Stops streaming, sets initial camera settings and voltage, and adjusts gain.
2. Searches for a voltage that minimizes the mean streak length in five images.
3. Sweeps approximately ±8% around that voltage, averaging two images at each
   step.
4. Fits the streak lengths to `sqrt(a^2 + (b * (V - V0))^2)`, where `V0`
   is the fitted minimum-streak voltage.
5. If the fitted voltage is in range, moves to it and attempts a 2D Gaussian
   fit to an image of the largest detected object.
6. Adds the results to the experiment summary.

Alternatively, `runParticleExperimentManual("trial1")` reads the current
supply voltage and uses it as the sweep center without the optimization step.
On completion, the manual routine commands 50 V and restarts streaming. The
automatic routine does not restart streaming and, when the fitted-voltage
capture succeeds, leaves the supply at that voltage. Both restore camera gain
to 27.

For lower-level measurements, `streakMeasures(vStart, vEnd, name, vStep,
numImages)` runs a voltage sweep, and `optimizeVoltage(vStart, blur)` performs
the voltage search.

## Results

Results are stored as Igor waves in the experiment:

- `root:StreakWidths:<name>`: mean measured streak length per sweep point.
- `root:StreakVoltages:<name>`: **commanded**, not read-back, sweep voltages.
- `root:StreakFits`: fitted coefficients and fit curves.
- `root:ExperimentSummary:MasterLog`: one row per completed trial.

The summary columns are, in order: estimated balance voltage, fitted voltage,
fitted voltage uncertainty, recorded camera gain, brightness returned by
auto-gain, and mean fitted Gaussian X/Y width. Run
`plotSummaryWithHistogram()` to plot fitted voltages with error bars and a
histogram. Save the Igor experiment to preserve results; the measurement
procedures do not explicitly export them.

The Gaussian fit uses hard-coded initial center guesses and does not enforce
its commented-out fit-success check. Inspect the images and fits before
relying on the reported width or voltage.

## Manual streak annotation

The separate Python annotation tool opens voltage-named TIFFs directly from a
ZIP archive and saves labels to JSON without modifying the images. It does not
control hardware or automatically track particles.

In PowerShell, from `NewIgor`:

```powershell
.\.venv\Scripts\python.exe visualization\streak_annotator.py
```

The local `.venv` contains the dependencies. To recreate it on another machine:

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements-annotator.txt
```

Images are displayed in numeric filename/voltage order; this does not establish
their acquisition order. Click a red thresholded region, or drag a rectangle
to select all bounding boxes it intersects. Hold Shift to add to the selection.
Use **Set IDs on selection** to apply the same ID or comma-separated IDs to
every selected box; **Mark selection as noise** and **Clear noise flag** also
apply to the entire selection. **Combine into one streak** joins selected boxes
into one bounding box and clears their existing IDs and noise flags. Select
**Draw missed streak box** and drag around a missed streak to add a manual box;
return to selection mode to assign its ID. Manual boxes can be deleted.

Keyboard shortcuts: **S** sets IDs, **N** marks noise, **A** selects draw-box
mode, **Q** selects region-selection mode, and **C** combines selected boxes.
Shortcuts are disabled while typing in text fields.

Use the two crossing fields and **Add pair** to record a
mutual crossing or ambiguous pair on the current frame. Labels and crossing
pairs are manual, not automatic predictions. Use **Save JSON** to save your
work and **Open JSON** to resume with the same ZIP; save before closing.

The tool displays a contrast-stretched image, but analyzes the original pixel
values. The threshold is the image-wide mean plus the specified number of
standard deviations after Gaussian smoothing. The red overlay shows detected
regions after minimum-area filtering; green boxes show their bounds. Adjust
settings and apply them to each frame as needed. Changing detection settings
clears that frame's region IDs, flags, combinations and manual boxes after
confirmation, because the regions can change; crossing pairs are retained. This preliminary segmentation
does not use Igor's background or ROI masks and is not guaranteed to reproduce
Igor's Gaussian filter or threshold exactly. Lengths are bounding-box
diagonals in pixels. JSON contains per-frame settings, thresholds, annotated
region geometry, IDs and noise flags, box edits, and crossing pairs; unannotated
detected regions are not saved. Manual boxes have unknown pixel area. A combined
box's centroid is its box center, and its diagonal spans the union of the boxes.

Edit `config/detection_settings.json` to change shared defaults: Gaussian sigma,
threshold multiplier, minimum area, ROI enablement, and ROI y bounds in pixels.
The ROI minimum is inclusive and maximum is exclusive; bounds are capped at the
image height. The annotator reads defaults on startup and rereads them when
**Optimized preset** is clicked. Existing annotations retain their saved
per-frame settings until changed. The comparison viewer and optimization script
read the JSON at startup.

The **Optimized preset** applies the JSON settings to the current frame. The ROI checkbox can
also be changed separately; click **Apply to this frame** to apply it. Cyan
lines show the configured search band.
Components are selected by centroid inside the
band; their complete boxes and threshold pixels remain visible outside it.
Existing annotations remain unchanged unless new settings are applied and
the clearing prompt is confirmed.

To view optimized detection alongside the saved ground truth:

```powershell
.\.venv\Scripts\python.exe visualization\compare_streak_detection.py
```

Use the buttons or arrow keys to navigate. The left panel shows the optimized
threshold mask and detected boxes; the right shows labeled ground-truth boxes.
Orange ground-truth boxes have centers outside the search band and are excluded
from the displayed match counts. The viewer is read-only. Use `--zip` and
`--annotations` for other input files.

### Run streak detection independently

```powershell
.\.venv\Scripts\python.exe streak_detection.py testdata\test_seq.zip --output detections.json
.\.venv\Scripts\python.exe streak_detection.py path\to\image.tiff
```

The standalone command accepts a TIFF or a ZIP of TIFFs and reads
`config/detection_settings.json` by default. Use `--settings path\to\settings.json` to
select another settings file. The Igor-calibrated absolute threshold applies
only to images acquired under the same camera, subtraction, blur, and ROI
conditions. For unrelated TIFFs, use a separate settings file with
`"threshold_mode": "adaptive"`; do not reuse the instrument's calibration.
Without `--output`, JSON is printed to standard
output. Results include per-image threshold, dimensions, voltage parsed from
the filename when numeric, and each region's label, centroid, inclusive
bounding box, area, and bounding-box diagonal. Region labels are local to each
image; this command does not track particles. The annotator, comparison viewer,
and tracker use the same detection implementation.

The Python API `streak_detection.detect_image(image)` takes a Pillow image,
reads `config/detection_settings.json`, and returns a list of detected regions. Pass
an optional settings file path as the second argument.

### Compare detection settings with annotations

From `NewIgor`, run:

```powershell
.\.venv\Scripts\python.exe optimize_streak_detection.py
```

This searches Gaussian sigma, image-wide mean-plus-standard-deviation threshold,
and minimum connected-component area against the labeled, non-noise bounding
boxes in `testdata/test_seq_annotations.json`. It writes ranked results to
`testdata/streak_optimization.json`. Use `--zip`, `--annotations`, and `--output` to
specify other paths.

The search ROI uses the configured y bounds, across the full width.
Candidates are selected by component centroid in this band, but their full
bounding boxes are retained so long streaks are not cut off at the band edges.
This is a search-region filter, not a pixel mask. The annotation GUI retains
its own per-frame settings until the preset or other settings are applied.

The optimizer searches a fixed grid plus the configured sigma, threshold, and
area values; it does not optimize the ROI bounds. The score is detection F1 times mean matched bounding-box IoU, with one-to-one
matches requiring IoU ≥ 0.2. Annotated box centers determine whether ground
truth falls inside the ROI. Unlabeled and noise regions are not ground-truth
streaks. These annotations include hand-drawn and combined boxes, not pixel
masks, and overlapping streaks cannot always be separated by connected
components. Scores therefore measure approximate box agreement, not tracking
accuracy or validated physical lengths. The search does not change Igor's
embedded procedures. The preset was optimized using the original center-third
ROI; rerun the search to assess settings for the extended ROI.

### Track streaks between frames

```powershell
.\.venv\Scripts\python.exe visualization\visualize_streak_tracking.py
```

This detects streaks using `config/detection_settings.json`, processes images in
ascending numeric voltage order, and writes `testdata/streak_tracks.json` (overwriting
that output if it already exists). For this test sequence, ascending voltage
is the confirmed acquisition order. `--zip`, `--detection-settings`,
`--tracking-settings`, and `--output` select alternative files. Use `--no-view`
to generate JSON without opening the viewer.

For integration, `detect_and_track.track_two_images(previous_image,
current_image)` accepts two Pillow images, detects both, and returns a dictionary
with `previous`, `current`, and `next_id`. Pass that result and the next Pillow
image to `detect_and_track.track_next_image(result, image)` to continue without
re-detecting the previous image. Both functions accept optional
`detection_settings_path` and `tracking_settings_path` keyword arguments. The
initial IDs are arbitrary and have no match score. Keep the returned `next_id`
with the result so IDs are not reused after a particle disappears.

For already detected regions, `track_streaks.track_regions(previous_regions,
current_regions, tracking_settings, next_id)` performs only matching and
returns `(frame, next_id)`. Load its tracking settings with
`track_streaks.load_tracking_settings(path)`.

Each current region is compared with every region in the immediately preceding
frame using bounding-box center distance and relative diagonal-length change.
`config/tracking_settings.json` controls the similarity scales, position weight,
displacement gate, minimum score, and ambiguity margin. A global one-to-one
assignment allows regions to remain unmatched. Unmatched detections get new IDs;
unmatched prior IDs are listed as missing and are not recovered in later frames.

The output retains all candidate scores, chosen matches, score margins, missing
IDs, and mutual overlap or competing-assignment flags. Scores are similarities,
not calibrated probabilities, and an ambiguous assignment is tentative. The
viewer shows green matched, orange ambiguous, and cyan new regions, with
candidate scores in the side panel. The detector can miss or merge streaks;
the tracker does not yet use the manual ground truth or resolve merged/split
particles. Review results against the annotations before experimental analysis.

## Siglent control and particle isolation

`SDG_FindSiglent()` lists matching USB VISA resources. Connect using
`SDG_Connect(serial)` (an empty string selects the instrument only when
exactly one matches), or use the hard-coded `SDG_ConnectFixed()`. The
`SDG_SetFrequency(freqHz)` function sets both channels' frequencies.

`isolateParticle(startFreq, minFreq, freqStep)` takes three images at each
frequency and lowers the frequency while multiple particles are detected. It
returns the frequency after three single-particle detections, or `-1` if no
particle is detected, the minimum frequency is reached, or an error occurs.
It attempts to restore the starting frequency on both channels before returning
after a frequency change. Restoration can fail if communication with the
instrument fails; check the instrument state if an error occurs.

For DC output, `SDG_InitDC()` configures and enables channel 1;
`SDG_SetDC(voltage)` divides its argument by 125 before sending the output
offset and checks the resulting offset against ±10 V. `SDG_Close()` disables
the output and closes the saved VISA handles. Confirm the scaling and output
range are appropriate for the connected hardware.
