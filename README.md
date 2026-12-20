<p align="center">
  <img src="LidarScanner/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="72" height="72" alt="">
</p>
<h1 align="center">LiDAR Scanner for iOS</h1>
<p align="center"><strong><a href="https://lidar.johnny-co.tech">Visit the live website</a></strong></p>
<p align="center">Scan rooms and objects with your iPhone or iPad and turn captures into 3D models, training datasets, or printable files.</p>
<p align="center">
  <a href="project.yml"><img src="https://img.shields.io/badge/iOS-17%2B-087F8C" alt="iOS 17 or later"></a>
  <a href="project.yml"><img src="https://img.shields.io/badge/Swift-5%20language%20mode-F05138" alt="Swift 5 language mode"></a>
  <a href="https://github.com/1155194577/lidar-scanner-ios/actions/workflows/ci.yml"><img src="https://github.com/1155194577/lidar-scanner-ios/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status on main"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-2D7A4C" alt="MIT license"></a>
</p>
<p align="center">
  <img src="docs/capture-workflow.svg" width="860" alt="Capture a room, object, or sensor session; preview models and recordings in My Scans; then export for training or CAD, print an STL, or share a web link or video.">
</p>
<p align="center">
  <a href="#quickstart">Quickstart</a> · <a href="#features">Features</a> · <a href="#try-it-in-a-browser">Browser demo</a> · <a href="#testing">Testing</a>
</p>

## Quickstart

On a Mac with **Xcode 16 or later**, open the checked-in project (no XcodeGen needed):

```sh
git clone https://github.com/1155194577/lidar-scanner-ios.git
cd lidar-scanner-ios
open LidarScanner.xcodeproj
```

1. In **Signing & Capabilities**, select your Apple ID's Personal Team and set a unique bundle identifier.
2. Select your connected device and press **Run** (⌘R). Enable Developer Mode if prompted; see the [full signing steps](#install-on-your-iphone-with-a-free-apple-id) if needed.
3. Tap **Room Scan**, walk around the room, then choose **Done → Save Scan**. The model appears in **My Scans**.

**Device requirements:** iOS/iPadOS 17+ and a LiDAR-equipped iPhone (iPhone 12 Pro/Pro Max or newer Pro model) or iPad Pro for depth capture. Object Scan also requires A14 or newer and Apple's Object Capture support; Space Scan needs iOS 18+. The simulator can run the app but cannot capture LiDAR.

## Features

| Feature | What it does |
| --- | --- |
| **Room Scan** | [RoomPlan](https://developer.apple.com/documentation/roomplan) captures parametric walls, doors, windows, and furniture in a USDZ model. |
| **Object Scan** | [Object Capture](https://developer.apple.com/documentation/realitykit/objectcapturesession) guides a walk around an object and reconstructs a textured USDZ on-device. |
| **Sensor Recording** | Saves full-resolution JPEGs, LiDAR depth, camera poses and intrinsics, feature points, IMU samples, and optional GPS in a [recording ZIP](#sensor-recording). |
| **Export for Training** | Writes upright images, camera transforms, and sparse points when available for nerfstudio or Brush. The source includes a [COLMAP text-model converter](LidarScanner/Model/ColmapExport.swift). |
| **Export for CAD** | Bundles a recording's metric, Z-up PLY point cloud, photos, and calibrated camera poses for CAD workflows. |
| **ScanMemory** | The [SubQ scripts](subq/README.md) compute ground truth from a recording and optionally send stripped metadata for long-context Q&A. |
| **3D Print & Offline Photo Print** | [Send a scan or photo to a print server](#printing-a-scan) to get an STL, or [build a photo-derived STL on-device](#offline-photo-print) after downloading the TripoSR models. |
| **Marketing Video** | Render [orbit or dolly clips](#marketing-video) on-device as MP4s with optional titles and a watermark. |
| **Cloudflare Share** | Publish a [browser-viewable 3D link](#cloudflare-sharing-and-storage), or use a separate private R2 storage bucket with expiring download links. |

## My Scans and file exports

Scans are saved as USDZ files under **My Scans**, where you can view them in 3D / AR (Quick Look), share them, print them, upload them to Cloudflare Storage, or delete them. They also appear in the Files app under *On My iPhone > LiDAR Scanner > Scans*.

To save an STL, open the share menu next to a room or object scan, choose **Export as STL**, and pick a location in Files. The STL uses millimeter coordinates and contains geometry only, without textures or printability repairs; a captured mesh may need cleanup before printing. A room or object scan's detail screen also offers **Export as PDF** (a two-page sheet with four views of the model) and **Export as Image** (a single PNG snapshot) through the share sheet. These exports run on the phone and keep the original USDZ.

For point clouds, open a scan's share menu in **My Scans**, select **Export Point Cloud**, and choose PLY (binary or ASCII), LAS, or E57. All formats use local coordinates in meters with Z up. New Space Scans export samples from the live LiDAR mesh, with ARKit surface colors where classified (not photographic colors). Other scans and older Space Scans export gray samples from the saved USDZ mesh vertices. PLY retains the ARKit class number; LAS stores those classes as user-defined values 64–70 (wall, floor, ceiling, table, seat, window, door).

Delete a scan in **My Scans** by swiping its row left, choosing **Delete** in the row's menu, or tapping the delete button on the scan's detail screen; deleting a scan also removes its captured LiDAR points, saved STL, and G-code.

## Cloudflare sharing and storage

**Share Online** publishes a browser viewer link that anyone with the URL can open without an account. Configure the upload token under **Settings → Online Sharing**; see the [share Worker setup](cloudflare/share-worker/README.md) to use your own deployment. Deleting a local scan does not remove its hosted copy.

**Cloudflare Storage:** from **My Scans** or a scan's detail screen, **Upload to Cloudflare** sends any scan or recording (USDZ, STL or the recording ZIP) to your private R2 bucket through the storage Worker, and the app returns a signed download link that is valid for 7 days. The **Cloudflare Uploads** screen (the icloud button in the **My Scans** toolbar) lists what this app uploaded, can fetch a fresh download link for an object, and can delete objects from the bucket; deleting is permanent and the old links stop working. The upload list is stored on this device, so reinstalling the app loses the list (the objects stay in the bucket).

Set the Worker URL and upload token in **Settings → Cloudflare Storage**. The default Worker URL is `https://lidar-scan-storage.1155194577.workers.dev`; the upload token is kept in the Keychain, device only, so it is not restored from a backup onto another device. To deploy your own Worker and bucket, see [`cloudflare/storage-worker/README.md`](cloudflare/storage-worker/README.md).

## Try it in a browser

Every CI run builds the app for the **iOS Simulator** and uploads it as the `LidarScanner-simulator` artifact. To run the app in a web browser with no Mac or iPhone:

1. Open the repo's **Actions** tab, click the latest CI run on `main`, and download the **LidarScanner-simulator** artifact from the *Artifacts* section (needs a GitHub login).
2. Unzip the downloaded artifact once — you get `LidarScanner.app.zip`.
3. Sign in to a free [appetize.io](https://appetize.io/upload) account and upload `LidarScanner.app.zip` (Appetize expects the `.zip` containing `LidarScanner.app`, not an unzipped `.app` folder).
4. Pick an iPhone model and tap **Run** — the app boots in the browser and you can tap through it like a real simulator.

**What works in a browser:** the home screen, My Scans library, Settings, print-server configuration and the Sketch to 3D photo flow's interface. **What cannot work without real hardware:** anything that needs the LiDAR sensor or ARKit (Room/Object/Space/Photo/Face Scan show their "unavailable" screens, and the browser session has no camera). For full testing, install on an iPhone as described below.

To run the same build in a local iOS Simulator on a Mac, unzip `LidarScanner.app.zip` to get `LidarScanner.app`, then drag it onto a simulator window or run `xcrun simctl install booted LidarScanner.app`. Paid cloud-device services like **BrowserStack App Live** can also load the app, but they need an Apple-signed .ipa and a paid plan; Appetize with the unsigned simulator build is the free path.

## Install on your iPhone with a free Apple ID

You need a Mac with Xcode 16 or newer. No paid developer account is needed.

1. Clone this repo and open `LidarScanner.xcodeproj` in Xcode.
2. In **Xcode > Settings > Accounts**, click **+** and sign in with your Apple ID.
3. Select the **LidarScanner** project, then the **LidarScanner** target > **Signing & Capabilities**. Keep *Automatically manage signing* on and set **Team** to *Your Name (Personal Team)*.
4. Change **Bundle Identifier** to something unique to you, e.g. `com.yourname.lidarscanner` (free teams can't use an identifier someone else has registered).
5. Connect your iPhone with a cable, unlock it and tap **Trust**. Choose it as the run destination in the Xcode toolbar.
6. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode** and restart when asked (iOS 16+; the option appears after the phone has been connected to Xcode).
7. Press **Run** (⌘R). The first time, the iPhone blocks the app: go to **Settings > General > VPN & Device Management**, tap your Apple ID under *Developer App*, and tap **Trust**. Run again.

Apps signed with a free Personal Team expire after 7 days; reconnect the phone and press Run again to refresh it. Your scans are kept.

## Using it

- **Object Distance:** point the rear camera at a person, cat or dog. The live boxes show the detected class, detection confidence and the median of reliable LiDAR depth samples inside each box, in metres. If no reliable samples are available, the box shows **No depth**. Use the grid button to show or hide the projected depth points (pink is near, cyan is far). Nothing is saved or uploaded.
- **Room Scan:** tap *Room Scan*, walk slowly around the room pointing the phone at walls, floor and furniture, tap **Done**, then **Save Scan**.
- **Photo Print:** point the phone at an object, tap where it sits on the surface, then tap its top. The app measures the height with LiDAR; tap **Take Photo & Print** to send one photo, that frame's LiDAR depth map and camera intrinsics, and the height to the print server. The server builds the full shape from the photo and fits it to the LiDAR depth of the visible side for true size and pose. Before printing, the app asks the server to check the shot; if the phone points more than 30° down, the background is cluttered or the object is cut off, it shows why with **Retake** or **Print Anyway**. If the check fails or takes over 45 s, it prints straight away.
- **Face Scan:** needs Face ID (the front TrueDepth camera). Hold the phone at arm's length, look straight at the screen, set the bust height (default 100 mm) and tap **Capture Face & Print**. The app sends the front-camera photo, its TrueDepth depth map, the camera and face poses and the ARKit face mesh with `mode=face`; the print server fills in the back of the head and returns a bust STL. Save the bust to keep it under **Face Prints** in My Scans, or share the STL. With **Settings → Face Scan → Turn-your-head capture** on (off by default; needs a print server with multi-view face support), tap **Start Face Scan**, look straight ahead, then slowly turn your head left and right as prompted: the app captures up to five views (front, about 30° and 60° each way) from the same AR session and uploads the extras as `view_count` plus `view_<i>_*` fields, so the server only has to guess the back of the head. **Print Now** prints with the views captured so far.
- **Sketch to 3D:** no LiDAR needed. Photograph a drawing on plain paper (or pick one from your photo library), set the print height and tap **Build 3D Model**. The app finds the page, keeps the dark ink's colour and builds the model on this iPhone with the same offline TripoSR models as Offline Photo Print (tap **Download Model** once; 411 MB, or 822 MB on devices with 8 GB of RAM). Thick, closed outlines give the best models; blank paper is ignored. Finished models are saved under **Sketches** in My Scans and print like any other STL.

Sketch to 3D and Photo Print can preview and share a separate colour model (GLB) when colour is available. Offline jobs use a small optional decoder downloaded on demand. The STL remains the print file; the server's colour preview shows the original reconstruction, before any LiDAR fusion or print preparation.
- **Object Scan:** follow the five-step guide to choose a matte, textured object and set up even light and a contrasting surface. Tap **Start Scanning**, **Continue**, fit the box snugly, then **Start Capture**. Stay about 30–60 cm away and circle slowly for three passes: chest height, lower near object height, then a rigid object flipped onto its side or a high angle. Follow the live coaching; **How to scan** reopens the guide. Tap **Finish** after three passes for better coverage. The model builds on the phone in a few minutes; keep the app open and the phone plugged in. **Skip** bypasses the guide, not device requirements. While capturing, a compact **walk card** in the top-right corner shows the object's point cloud captured so far, an arrow that advances around it as photos are taken, the live coaching hint (for example **Keep walking round the object**), and a photo counter — it turns into a checkmark and **Ready** when the pass is complete.
- **Space Scan (iOS 18+):** tap **Start Capture** and move slowly around the room. The app takes photos as you change position or aim; tap the camera button to take one manually. In the live feed, green marks LiDAR mesh surfaces likely visible in a saved photo. Untinted areas may need another pass or may not yet have a LiDAR mesh. Shoot overlapping views from different angles even where you see green. Tap **Finish & Build** to reconstruct on the phone and save a textured USDZ in **My Scans**, turned upright by matching the reconstruction's camera poses to ARKit's. The overlay estimates photo coverage, not reconstruction quality or the final model's scale. Needs an iPhone Pro or iPad Pro with LiDAR.

## Sensor Recording

**Sensor Recording** captures everything the sensors say, one bundle per recording in **My Scans** (a zip you can open in the Files app). The bundle is format version 2 (`formatVersion` in `summary.json` and every metadata line):

- **`frames/000000.jpg` …** — the camera, one full-resolution JPEG per captured frame, in sensor orientation (see `imageOrientation` to rotate upright).
- **`depth.raw`** — LiDAR scene depth per frame: an 8-byte `LSDEPTH1` magic, little-endian width and height, then float32 metres row-major with ARKit confidence bytes after each frame.
- **`depth_smoothed.raw`** — the same layout for ARKit's temporally smoothed depth, when the device supports it. Compare it with `depth.raw` to filter LiDAR noise.
- **`imu.jsonl`** — one device-motion sample per line from Core Motion at 60 Hz: timestamp (shared uptime clock with ARKit), rotation rate (rad/s), user acceleration and gravity (g), and attitude quaternion. These are Core Motion's fused values, not raw sensor readings. Aligns with the camera frames by timestamp.
- **`metadata.jsonl`** — one JSON object per captured frame: `formatVersion`, ARKit timestamp, wall-clock time and seconds since start, the camera-to-world pose (column-major, world +Y up) and the same pose in OpenCV convention (`poseOpenCV`, camera x right, y down, z away), pinhole intrinsics, EXIF orientation, tracking state, world-mapping status, exposure duration and offset, the estimated exposure midpoint timestamp, the light estimate (ambient intensity and colour temperature), camera ISO and white-balance gains plus whether exposure and white balance were locked, ARKit's sparse raw feature points (world positions with ARKit's ids), plane-anchor classifications and mesh-anchor count, the byte ranges of that frame's raw and smoothed depth, whether its JPEG was written, and the nearest in-window GPS fix by timestamp (if available). Compare poses only within the same `poseSegment`; the segment changes after an AR interruption or a transition into or out of relocalization.
- **`gps.jsonl`** — one JSON object per valid GPS fix delivered during recording: time, latitude, longitude, horizontal accuracy, altitude, speed and course. Empty if no fixes are available.
- **`summary.json`** — `formatVersion`, captured frame count, total and capture drops, image and depth dimensions, device model, OS and app versions, and start/end locations.

On iOS 16+ the app locks exposure and white balance (via `configurableCaptureDeviceForPrimaryCamera`, when the device has an ultra-wide camera) and reads ISO and white-balance gains, and Core Motion records device-motion samples alongside the session. ARKit exposes no lens-distortion data (intrinsics are pinhole), so no distortion table is in the bundle.

Needs an iPhone or iPad with LiDAR, and location permission for the GPS stamps.

**Export for Training** on a recording (in My Scans or on its detail screen) writes a dataset for 3D Gaussian splatting and NeRF training: upright `images/`, `transforms.json` in the nerfstudio/Instant-NGP format (PINHOLE intrinsics and row-major camera-to-world matrices in the Blender/OpenGL convention, world +Z up), `sparse_points.ply` from ARKit's feature points when there are any, and a `README.txt` with the exact commands. Only the largest `poseSegment` is kept, because poses are not comparable across segments. The same folder loads in nerfstudio (`ns-train splatfacto`), Brush and LichtFeld Studio. The `ColmapExport` type in the app source converts it to a COLMAP text model (`cameras.txt`, `images.txt`, `points3D.txt`) for LichtFeld Studio's COLMAP import.

When the gap check finds a part that wasn't captured, you can either rescan it or keep the model as is. **Export STL (Filled)** on the gap screen, or **Export as STL (Fill Holes)** in the share menu of a room or object scan, patches closed boundary loops on-device and offers the STL for saving. Filling is a geometric interpolation, not a reconstruction: it doesn't recover missing detail or guarantee a watertight result for every mesh. The original USDZ is never modified.

## ScanMemory (SubQ)

[`subq/`](subq/README.md) turns one Sensor Recording bundle into a long-context question. `scan_memory.py` computes deterministic ground truth from `metadata.jsonl` (frames, duration, tracking states, when each plane class first appears, trajectory, bounding box, ISO/exposure, most feature points) and, with `--call`, sends the whole stripped metadata to SubQ Savant in one request; `scan_memory_slim.py` sends one compact line per frame instead. GPS and absolute timestamps are stripped before anything is sent, the key comes from `SUBQ_API_KEY`, and no scan data is in the repo.

## Offline Photo Print

**Settings → Offline Photo Print** builds photo prints on the iPhone with no internet. Tap **Download Model** once (about 822 MB on devices with 8 GB of RAM such as iPhone 15 Pro, which get the full-precision fp16 models for sharper geometry; about 411 MB of int8 everywhere else — the app falls back to int8 automatically if the fp16 build is not published yet. Both come from the [3d-print `triposr-coreml-v1` release](https://github.com/1155194577/3d-print/releases/tag/triposr-coreml-v1); the app compiles them and keeps them out of iCloud backup), then turn on **Build photo prints on this iPhone**. **Take Photo & Print** then skips the server: Vision cuts out the object, the encoder turns it into triplanes, the decoder samples density on a 256³ grid in 65,536-point chunks, marching cubes makes the surface (on the GPU with a Metal compute kernel, falling back to the CPU where Metal is unavailable) and the app scales it to the measured height, base on the bed, as an STL in the usual print banner. It does not use the LiDAR depth for pose and does not repair the mesh like the server does; the photo check is skipped. How the models were made and measured: [`edge/`](https://github.com/1155194577/3d-print/tree/main/edge) in 3d-print.

## Printing a scan

Tap the printer icon on a scan in **My Scans**, or **Take Photo & Print** in Photo Print.
Printing runs as an app-wide job: you can close the photo screen, return Home, or start a
Room/Object scan while it works. A compact banner follows you across screens. Tap
**STL ready — Share** when finished to send the file to a slicer or *Save to Files*.

Set the server and token in **Settings** (gear icon on the home screen). The default server is `https://slesvci--3d-print-web.us-east.modal.run`, set by `PRINT_BASE_URL` in `project.yml`; the token (`PRINT_API_TOKEN`) is kept in the Keychain.

**Settings > Print Options > Save print material** is off by default. Turn it on with a compatible server to request topology optimisation for new Object Scan and Photo Print jobs. The STL result shows the reported reduction in model volume or why the server skipped optimisation. A volume reduction does not validate a part for use under load.

The app calls:

```
POST {server}/print   multipart/form-data, Authorization: Bearer <token>
  mesh=<scan .usdz, metres>          (or photo=<jpeg> + height_mm=<number>)
  optimise=true only when requested; adds an optimise stage and report.optimise
    {volume_saved_pct, volume_cm3_before, volume_cm3_after} or {skipped}
  every photo also sends camera_transform=[16 floats, column-major camera-to-world, +Y up,
    camera x/y = the uploaded photo's pixel axes] and image_orientation (1 when already upright)
  with LiDAR depth it also sends, from the same frame (photo left in sensor orientation):
    depth=<float32 LE metres, row-major, NaN = no reading>  depth_width, depth_height
    depth_confidence=<uint8 0/1/2>   image_orientation=<EXIF 1|3|6|8>
    intrinsics={"fx","fy","cx","cy","width","height"} (photo pixels)
    object_points=[[u,v] base, [u,v] top] (measured points projected into the photo, pixels)
→ 200 model/stl  (X-Print-Report header); errors are JSON {"detail"}

Signed uploads (servers that have POST /print/uploads; others get the multipart POST above):
1. POST {server}/print/uploads   JSON, Authorization: Bearer <token>
     {"job_id": "<client uuid>", "files": {"photo": {"content_type", "size"}, ...}}
     (only the files the print has: mesh, photo, depth, depth_confidence, face_vertices)
   → 200 {"job_id", "expires_in", "uploads": {"photo": {"url", "method": "PUT", "headers"}, ...}}
2. PUT each file to its url with exactly those headers (background URLSession, no Bearer token);
   a 403 (expired URL) asks step 1 again for that file
3. POST {server}/print   job_id, uploaded=photo,depth,...  + the usual form fields, no file parts
   → the same NDJSON stream; 409 {"detail", "missing": [...]} re-uploads those files and resends

POST {server}/photo-check   before a Photo Print: photo=<upright jpeg> + camera_transform
→ 200 {"ok", "issues": [{"code": steep_angle|cluttered_background|cut_off, "message"}], "camera_pitch_deg", ...}
```

A cold start of the live server can take about 4 minutes, so the first print can be slow; the app waits up to 10 minutes per request.

For offline development, run the stub, which answers every valid request with a 20 mm cube:

```sh
python3 scripts/print_stub.py --token stub-token   # listens on port 8765
```

The stub streams stages over `--delay` seconds (default 12), flushing a heartbeat at least
every 2 seconds, and still supports legacy STL clients. Use `--fail-stage repair` for a
mid-stream error, or set the app's server URL to `http://127.0.0.1:8765/fail` to exercise
failure/Retry UI against the same stub instance. The stub also hands out signed upload
URLs on itself: `/expire` makes each job's first URL per file already expired, `/drop` makes the
first submit report a file missing (409), `/legacy` answers 405 to `/print/uploads`, `/deny` refuses every PUT with 403, `/slow` takes 4 s per PUT; modes combine,
e.g. `http://127.0.0.1:8765/expire-drop`. No second stub is required by the UI tests.
The stub simulates material savings without changing the cube; add `/skipopt` to simulate a skipped optimisation.
It keeps jobs in memory, supports replay/result routes and idempotent submissions, and
continues processing after a client disconnects. Restarting it clears its jobs.

Then set Settings to `http://localhost:8765` (simulator) or your Mac's address, e.g. `http://192.168.1.20:8765` (iPhone, allow local network access when asked), with token `stub-token`.

## Marketing Video

Open a scan in **My Scans**, then tap **Marketing Video** on its detail screen (recordings do not have it). The sheet renders a short clip of the model:

- **Camera template:** Orbit 360°, Orbit 180° or Dolly In.
- **Aspect ratio:** 9:16 (1080 × 1920), 1:1 (1080 × 1080) or 16:9 (1920 × 1080), at 30 fps.
- **Background:** dark, studio or light.
- **Text:** an optional title and subtitle, placed at the top or bottom, and a watermark reading "Scanned with LiDAR Scanner" that is on by default.

**Export Video** renders an H.264 MP4 on the phone (SceneKit, on iOS 17 or later) and opens the share sheet when it finishes. The same sheet offers **Share Video** again and **Save to Photos**.

## Upload to TestFlight

TestFlight needs a paid Apple Developer Program account and a signed, archived build, so it is not part of the free-Personal-Team flow above. The **TestFlight** workflow (`.github/workflows/release.yml`) archives the Release configuration and uploads it to App Store Connect automatically; run it from the Actions tab or by pushing a tag like `v1.0.0`.

One-time setup:

1. In App Store Connect: **Users and Access > Integrations > App Store Connect API** — create a team key with *Developer* access for uploads and note the key ID and issuer ID.
2. Register bundle ID `com.lidarscanner.app` in your Apple Developer account and create its App Store Connect app record. If you use a different bundle ID, update `project.yml`, run `xcodegen generate`, and commit the regenerated project.
3. Export an **Apple Distribution certificate** with its private key as a password-protected `.p12` file. Have an Account Holder or Admin create and download an [App Store Connect provisioning profile](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile) for the app's bundle ID using that same certificate.
4. Add these repository secrets (**Settings > Secrets and variables > Actions**):
   - `APPLE_TEAM_ID` — your 10-character Team ID (Membership page).
   - `BUILD_CERTIFICATE_P12_BASE64` — the `.p12` file, base64-encoded (`base64 -i cert.p12 | pbcopy`).
   - `BUILD_CERTIFICATE_PASSWORD` — the password you set when exporting the `.p12`.
   - `BUILD_PROVISION_PROFILE_BASE64` — the matching profile, base64-encoded (`base64 -i app.mobileprovision | pbcopy`).
   - `APP_STORE_CONNECT_KEY_ID` and `APP_STORE_CONNECT_ISSUER_ID` — from the API key.
   - `APP_STORE_CONNECT_API_KEY_P8_BASE64` — the `.p8` key file, base64-encoded (`base64 -i AuthKey_KEYID.p8 | pbcopy`).

CI verifies the unsigned Release archive without Apple credentials. The TestFlight workflow signs with the installed certificate and profile and uses the API key only for export/upload; the Xcode project's local signing settings are unchanged. After Apple processes the upload, the build appears under **TestFlight** in App Store Connect. `ITSAppUsesNonExemptEncryption` is already `false` in `Info.plist`. Before releasing, set `CURRENT_PROJECT_VERSION` in `project.yml` to a new build number (and update `MARKETING_VERSION` for a new app version), then regenerate and commit the Xcode project. Renew the certificate and profile in GitHub before they expire.

## Project layout

The SwiftUI app creates a shared `ScanStore` for local files and a `PrintJobManager` for jobs that continue as you navigate. Capture views use RoomPlan, RealityKit, and ARKit; export and service code reads the saved models and recordings.

| Path | Responsibility |
| --- | --- |
| [`LidarScanner/App/`](LidarScanner/App/) | SwiftUI entry point, shared state, and test launch arguments |
| [`LidarScanner/Views/`](LidarScanner/Views/) | Capture flows, My Scans, settings, and previews |
| [`LidarScanner/Model/`](LidarScanner/Model/) | Capture data, local storage, exporters, on-device reconstruction, and print/share clients |
| [`LidarScannerTests/`](LidarScannerTests/) · [`LidarScannerUITests/`](LidarScannerUITests/) | Unit and simulator UI tests |
| [`cloudflare/`](cloudflare/) · [`subq/`](subq/) | Share/storage Workers and ScanMemory scripts |
| [`project.yml`](project.yml) | XcodeGen source for the checked-in Xcode project |

## Testing

CI starts a local print stub, then runs the `LidarScanner` scheme's unit and UI tests on an iPhone simulator. In one terminal, start the stub:

```sh
python3 scripts/print_stub.py --host 127.0.0.1 --port 8765 --token stub-token
```

In another terminal, pick a simulator from `xcrun simctl list devices available` and substitute its UDID below:

```sh
SIM_ID='replace-with-iphone-simulator-udid'
xcodebuild test -project LidarScanner.xcodeproj -scheme LidarScanner \
  -destination "platform=iOS Simulator,id=$SIM_ID" \
  -derivedDataPath build
```

To opt into live print tests, set `TEST_RUNNER_PRINT_LIVE_URL` and `TEST_RUNNER_PRINT_LIVE_TOKEN` in the `xcodebuild` environment. Simulator tests exercise navigation, unsupported-device screens, the scan library, and printing with seeded data; verify real capture on a physical device. The [CI workflow](.github/workflows/ci.yml) also tests both Cloudflare Workers, builds the simulator artifact, and verifies an unsigned device archive.

## Contributing

Open an issue for a bug or feature idea, or send a focused pull request. For capture bugs, include your device model, OS version, scan mode, and steps to reproduce; leave private scans and location data out of reports. Run the tests relevant to your change and note any on-device checks in the PR.

If you change [`project.yml`](project.yml), install [XcodeGen](https://github.com/yonaskolb/XcodeGen), run `xcodegen generate`, and commit the regenerated project alongside it.

## License

MIT. See [`LICENSE`](LICENSE).
