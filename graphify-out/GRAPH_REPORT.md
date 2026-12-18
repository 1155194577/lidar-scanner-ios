# Graph Report - lidar-scanner-ios  (2026-12-16)

## Corpus Check
- 81 files · ~80,423 words
- Verdict: corpus is large enough that graph structure adds value.
- Unclassified: 16 file(s) not represented in the graph (top: .usdz 4, .usda 3, (none) 2)

## Summary
- 2078 nodes · 4912 edges · 113 communities (88 shown, 25 thin omitted)
- Extraction: 89% EXTRACTED · 11% INFERRED · 0% AMBIGUOUS · INFERRED: 537 edges (avg confidence: 0.85)
- Token cost: 0 input · 0 output

## Community Hubs (Navigation)
- LidarScannerUITests
- ObjectDistanceView & ObjectDepth
- PrintServiceTests
- SpaceScanView & SpaceScanUpright
- SketchImageProcessorTests & SketchImageProcessor
- PhotoPrintView
- PointCloudWriter
- SensorRecordView
- PrintJobManager & PrintServiceTests
- PrintJobManager
- ScanShareService
- PrintService
- ScanStoreTests & ScanStore
- SpaceScanCapture
- PrintJobManager & PrintService
- PrintService
- release
- RoomScanView
- PrintableMesh & OnDeviceMeshTests
- SensorRecording
- SensorRecording
- ScanMeshOverlay
- OnDeviceTripoSR
- PrintJobManager
- HomeView
- ScansListView & ScanStore
- FaceScanView
- STLExporter
- PointCloudExporter & PrintService
- ScanSurfaceClass
- SensorRecordingTests
- print stub
- RoomPlanExporter
- OnDeviceTripoSR
- SensorRecordingTests & ScanShareServiceTests
- ActivityView
- ObjectScanView
- FaceCaptureTests
- SensorRecordView & SpaceScanCapture
- ModelGapView
- worker
- MeshHoleFinder
- PrintService
- ObjectScanView
- DepthCapture & PrintServiceTests
- ScanStore
- SpaceScanCoverage
- ObjectScanView
- project
- PrintService
- PrintService
- SpaceScanCapture
- SketchView
- DeviceSupport
- SettingsView & KeychainStore
- ObjectScanCoachingTests & ObjectScanCoaching
- print stub
- PrintableMesh & PrintService
- SensorRecording
- ci
- OnlineShareButton & PhotoPrintView
- FaceCapture
- ScansListView
- SketchView
- STLPreview
- project
- MarchingCubesMetal & RoomPlanExporter
- FaceScanView
- README
- PrintUploadPreview
- SensorRecording
- ScansListView
- PrintJobBanner
- PrintService
- README
- print stub
- README
- ci
- MarchingCubes
- OnDeviceTripoSR
- PrintService
- project
- worker.test
- OnDeviceModelStoreTests
- ObjectScanView
- project
- project
- README
- SpaceScanTests
- project
- README
- print stub
- LidarScannerApp
- OnDeviceTripoSR & SketchImageProcessor
- OnDeviceTripoSR
- OnDeviceTripoSR
- PointCloudWriter
- PrintJobManager
- MeshHoleFinderTests
- print stub
- make icon
- SketchImageProcessor
- project
- README
- SensorRecordView
- OnDeviceTripoSR & OnDeviceMeshTests
- SensorRecording
- SensorRecording
- SensorRecordView

## God Nodes (most connected - your core abstractions)
1. `PrintJobManager` - 94 edges
2. `PrintServiceTests` - 84 edges
3. `LidarScannerUITests` - 74 edges
4. `ScanStore` - 57 edges
5. `PrintService` - 52 edges
6. `PrintJob` - 48 edges
7. `PhotoPrintModel` - 43 edges
8. `SensorRecordingSession` - 43 edges
9. `FaceScanModel` - 37 edges
10. `SpaceScanCapture` - 36 edges

## Surprising Connections (you probably didn't know these)
- `LiDAR Scanner App Icon` --references--> `LiDAR Scanner for iOS`  [INFERRED]
  LidarScanner/Assets.xcassets/AppIcon.appiconset/AppIcon.png → README.md
- `PrintServiceTests` --calls--> `CameraIntrinsics`  [INFERRED]
  LidarScannerTests/PrintServiceTests.swift → LidarScanner/Model/DepthCapture.swift
- `PrintServiceTests` --calls--> `DepthCapture`  [INFERRED]
  LidarScannerTests/PrintServiceTests.swift → LidarScanner/Model/DepthCapture.swift
- `Online Sharing` --conceptually_related_to--> `LiDAR Scanner for iOS`  [INFERRED]
  cloudflare/share-worker/README.md → README.md
- `Put` --references--> `Data`  [EXTRACTED]
  LidarScannerTests/PrintServiceTests.swift → LidarScanner/Model/PointCloudWriter.swift

## Import Cycles
- None detected.

## Hyperedges (group relationships)
- **Sensor recording bundle contents** — readme_sensor_recording, readme_sensor_bundle, readme_depth_raw, readme_depth_smoothed_raw, readme_imu_jsonl, readme_metadata_jsonl, readme_gps_jsonl, readme_summary_json [INFERRED 0.95]
- **Print pipeline** — readme_photo_print, readme_print_server, readme_print_job, readme_signed_uploads, readme_photo_check [INFERRED 0.85]
- **On-device reconstruction stack** — readme_offline_photo_print, readme_sketch_to_3d, readme_triposr_coreml_models, readme_marching_cubes_metal [INFERRED 0.85]

## Communities (113 total, 25 thin omitted)

### Community 1 - "ObjectDistanceView & ObjectDepth"
Cohesion: 0.06
Nodes (18): CameraImageRotation, down, left, right, up, ObjectDepth, .hasDepth, Sample (+10 more)

### Community 2 - "PrintServiceTests"
Cohesion: 0.07
Nodes (7): PrintUploading, FakeUploader, Put, .puts, PrintServiceTests, .modelCheckReports, StubProtocol

### Community 3 - "SpaceScanView & SpaceScanUpright"
Cohesion: 0.06
Nodes (26): SpaceScanUpright, Entry, PackageError, compressedEntry, missingRootLayer, notAZipArchive, Rotation, SpaceScanLiveView (+18 more)

### Community 4 - "SketchImageProcessorTests & SketchImageProcessor"
Cohesion: 0.09
Nodes (5): SketchImageProcessor, PagePolarity, darker, lighter, SketchImageProcessorTests

### Community 5 - "PhotoPrintView"
Cohesion: 0.07
Nodes (13): MeasureARView, Coordinator, PhotoPrintModel, .fakePitchDegrees, .heightMM, .instruction, Shot, .body (+5 more)

### Community 6 - "PointCloudWriter"
Cohesion: 0.08
Nodes (13): CryptoKit, E57Pages, PointCloudFormat, e57, .fileExtension, las, plyASCII, plyBinary (+5 more)

### Community 7 - "SensorRecordView"
Cohesion: 0.06
Nodes (9): ARFrame, SensorRecordingCamera, SensorRecordingSession, SensorRecordView, .body, .controls, .gpsLine, .status (+1 more)

### Community 8 - "PrintJobManager & PrintServiceTests"
Cohesion: 0.14
Nodes (5): PrintJobManager, .directory, PrintResultView, .body, .optimisationSummary

### Community 9 - "PrintJobManager"
Cohesion: 0.10
Nodes (9): PrintJob, .isFinished, .result, .pendingPresentation, Transfer, download, stream, PrintModelCheck (+1 more)

### Community 10 - "ScanShareService"
Cohesion: 0.08
Nodes (14): FoundationNetworking, ScanShareService, NoRedirects, ShareError, .errorDescription, invalidModel, invalidResponse, invalidServer (+6 more)

### Community 11 - "PrintService"
Cohesion: 0.13
Nodes (14): MultipartForm, PrintFormBuilder, PrintService, .configuredBaseURL, .defaultBaseURL, JobRoute, events, gcode (+6 more)

### Community 13 - "SpaceScanCapture"
Cohesion: 0.10
Nodes (6): SpaceScanCamera, SpaceScanCapture, .canTakePhoto, Overlay, photoCoverage, surfaceTypes

### Community 14 - "PrintJobManager & PrintService"
Cohesion: 0.06
Nodes (30): CodingKeys, accepted, baseURL, error, id, kind, modelCheck, name (+22 more)

### Community 15 - "PrintService"
Cohesion: 0.12
Nodes (8): PrintProgress, PrintTransfer, Output, bytes, remote, .streaming, SessionUploader, UploadProgress

### Community 16 - "release"
Cohesion: 0.07
Nodes (29): concurrency, group, queue, APP_STORE_CONNECT_API_KEY_P8_BASE64, APP_STORE_CONNECT_ISSUER_ID, APP_STORE_CONNECT_KEY_ID, BUILD_CERTIFICATE_P12_BASE64, BUILD_CERTIFICATE_PASSWORD (+21 more)

### Community 17 - "RoomScanView"
Cohesion: 0.09
Nodes (11): RoomCaptureContainer, RoomScanController, Phase, failed, idle, processed, processing, saved (+3 more)

### Community 18 - "PrintableMesh & OnDeviceMeshTests"
Cohesion: 0.13
Nodes (5): MarchingCubes, Mesh, ColourMesh, PrintableMesh, OnDeviceMeshTests

### Community 19 - "SensorRecording"
Cohesion: 0.16
Nodes (11): CameraIntrinsics, Side, FeaturePoints, IMUSample, PlaneAnchorDigest, RecordingFrameClock, RecordingPoseConverter, RecordingSummary (+3 more)

### Community 20 - "SensorRecording"
Cohesion: 0.12
Nodes (10): .data, DepthRecordingWriter, openRecordingFile(), RecordingBundleWriter, RecordingFileError, .errorDescription, imageEncodingFailed, incompleteMetadata (+2 more)

### Community 21 - "ScanMeshOverlay"
Cohesion: 0.12
Nodes (4): ScanMeshOverlay, .supportsClassification, ScanMeshSnapshot, Patch

### Community 22 - "OnDeviceTripoSR"
Cohesion: 0.14
Nodes (11): OnDeviceModelStore, AssetDownloadFailure, .errorDescription, AssetMissingError, .errorDescription, .compiledURLs, .directory, .isInstalled (+3 more)

### Community 23 - "PrintJobManager"
Cohesion: 0.11
Nodes (4): PrintBackgroundDownload, PrintBackgroundUpload, TaskBox, UserNotifications

### Community 24 - "HomeView"
Cohesion: 0.14
Nodes (16): FaceScanView, .body, .cameraPreview, HomeView, .body, ModeRow, .body, ScanModeView (+8 more)

### Community 25 - "ScansListView & ScanStore"
Cohesion: 0.13
Nodes (15): ScanFile, .id, .name, .onlineShareFiles, .optionalShareSTL, .printedColourURL, .printedGCodeURL, ScanDetailView (+7 more)

### Community 26 - "FaceScanView"
Cohesion: 0.11
Nodes (6): FaceScanModel, .canPrintNow, .capturedCount, .instruction, .progressText, .controls

### Community 27 - "STLExporter"
Cohesion: 0.15
Nodes (8): STLExporter, ExportError, .errorDescription, noTriangles, tooManyTriangles, unreadableScan, MeshPart, STLFile

### Community 28 - "PointCloudExporter & PrintService"
Cohesion: 0.13
Nodes (9): PointCloudExporter, PointCloudFile, URL, .colourSidecar, .existingColourSidecar, .gcodeSidecar, RoomScanView, .bottomPanel (+1 more)

### Community 29 - "ScanSurfaceClass"
Cohesion: 0.11
Nodes (12): ScanSurfaceClass, ceiling, door, none, .rgb, seat, table, .title (+4 more)

### Community 30 - "SensorRecordingTests"
Cohesion: 0.26
Nodes (3): FrameJob, RecordingDepth, SensorRecordingTests

### Community 31 - "print stub"
Cohesion: 0.12
Nodes (4): check_depth(), check_pose(), main(), photo_check()

### Community 32 - "RoomPlanExporter"
Cohesion: 0.15
Nodes (6): RoomPlanExporter, ExportError, .errorDescription, renderingUnavailable, unreadableScan, RoomPlanExporterTests

### Community 33 - "OnDeviceTripoSR"
Cohesion: 0.15
Nodes (3): OnDeviceTripoSR, .isAvailable, .isEnabled

### Community 34 - "SensorRecordingTests & ScanShareServiceTests"
Cohesion: 0.18
Nodes (6): CoreLocation, CoreVideo, Foundation, LidarScanner, PDFKit, XCTest

### Community 35 - "ActivityView"
Cohesion: 0.12
Nodes (5): ActivityView, SharedSTLInspection, .activityImage, .activityTitle, .activityType

### Community 36 - "ObjectScanView"
Cohesion: 0.14
Nodes (13): CaptureControls, .body, .photoCount, .stepHeader, CapturedPointsPreview, .body, ObjectScanView, .body (+5 more)

### Community 38 - "SensorRecordView & SpaceScanCapture"
Cohesion: 0.19
Nodes (9): ARKit, AVFoundation, CoreImage, CoreMotion, ImageIO, simd_float4x4, .columnMajor, RealityKit (+1 more)

### Community 40 - "worker"
Cohesion: 0.18
Nodes (14): viewerPage(), viewerScript, authorized(), failure(), fetch(), FILE, fileHeaders, matchesFormat() (+6 more)

### Community 41 - "MeshHoleFinder"
Cohesion: 0.16
Nodes (10): MeshGapReport, MeshHole, .rescanInstruction, Side, bottom, side, top, .width (+2 more)

### Community 42 - "PrintService"
Cohesion: 0.27
Nodes (5): PrintUploadState, .legacy, Stored, .supportsConfirmation, .uploadedNames

### Community 43 - "ObjectScanView"
Cohesion: 0.20
Nodes (3): ObjectScanModel, .imagesDirectory, .isFinished

### Community 44 - "DepthCapture & PrintServiceTests"
Cohesion: 0.12
Nodes (4): CoreGraphics, CameraPose, DepthCapture, .depthData

### Community 45 - "ScanStore"
Cohesion: 0.12
Nodes (12): ScanKind, face, .folderName, .isStandalonePrint, object, photo, record, room (+4 more)

### Community 46 - "SpaceScanCoverage"
Cohesion: 0.22
Nodes (4): Depth, Photo, Shot, .location

### Community 47 - "ObjectScanView"
Cohesion: 0.19
Nodes (5): .body, ObjectSurfacePreviewCamera, ObjectSurfacePreviewSession, ScanSurfaceLegend, .body

### Community 48 - "project"
Cohesion: 0.12
Nodes (17): properties, NSAllowsLocalNetworking, CFBundleDisplayName, CFBundleShortVersionString, CFBundleVersion, ITSAppUsesNonExemptEncryption, LSSupportsOpeningDocumentsInPlace, NSAppTransportSecurity (+9 more)

### Community 49 - "PrintService"
Cohesion: 0.17
Nodes (6): Data, PhotoExtraView, PrintInput, face, mesh, photo

### Community 50 - "PrintService"
Cohesion: 0.23
Nodes (10): PrintPayload, .fields, File, .files, Part, field, file, StoredPart (+2 more)

### Community 53 - "DeviceSupport"
Cohesion: 0.19
Nodes (10): LaunchArguments, DeviceSupport, .faceScan, .hasLiDAR, .objectDistance, .objectScan, .photoPrint, .roomScan (+2 more)

### Community 54 - "SettingsView & KeychainStore"
Cohesion: 0.19
Nodes (8): KeychainStore, .configuredToken, SettingsView, .body, .endpointPreview, ShareTokenField, .body, Security

### Community 55 - "ObjectScanCoachingTests & ObjectScanCoaching"
Cohesion: 0.17
Nodes (3): ObjectScanCoaching, .hint, ObjectScanCoachingTests

### Community 57 - "PrintableMesh & PrintService"
Cohesion: 0.25
Nodes (8): GLTF, Accessor, Mesh, Primitive, View, PhotoCheck, Issue, Event

### Community 59 - "ci"
Cohesion: 0.19
Nodes (13): runs-on, steps, timeout-minutes, jobs, device-archive, test, if, name (+5 more)

### Community 60 - "OnlineShareButton & PhotoPrintView"
Cohesion: 0.19
Nodes (6): OnlineShareButton, .body, Link, .id, PrintedModel, .id

### Community 61 - "FaceCapture"
Cohesion: 0.24
Nodes (3): Depth, Intrinsics, View

### Community 63 - "SketchView"
Cohesion: 0.19
Nodes (5): SketchView, .body, .content, .imageArea, .body

### Community 64 - "STLPreview"
Cohesion: 0.28
Nodes (4): STLMesh, STLPreview, .body, STLScene

### Community 65 - "project"
Cohesion: 0.15
Nodes (13): ASSETCATALOG_COMPILER_APPICON_NAME, ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME, CODE_SIGN_STYLE, CURRENT_PROJECT_VERSION, DEVELOPMENT_TEAM, GENERATE_INFOPLIST_FILE, MARKETING_VERSION, PRINT_BASE_URL (+5 more)

### Community 66 - "MarchingCubesMetal & RoomPlanExporter"
Cohesion: 0.17
Nodes (6): Combine, MetalMarchingCubes, .isSupported, Metal, SceneKit, simd

### Community 68 - "README"
Cohesion: 0.24
Nodes (11): LiDAR Scanner App Icon, LiDAR Scanner for iOS, My Scans, Object Capture, Object Scan, PhotogrammetrySession, Point Cloud Export, Room Scan (+3 more)

### Community 69 - "PrintUploadPreview"
Cohesion: 0.25
Nodes (3): PrintUploadPreview, .body, .mainUpload

### Community 70 - "SensorRecording"
Cohesion: 0.27
Nodes (3): RecordingArchive, RecoveryError, .errorDescription

### Community 71 - "ScansListView"
Cohesion: 0.18
Nodes (6): RoomPlanExportFormat, image, pdf, PhotosUI, QuickLook, UIKit

### Community 72 - "PrintJobBanner"
Cohesion: 0.22
Nodes (6): PrintJobBannerModifier, Presentation, .id, result, upload, View

### Community 74 - "README"
Cohesion: 0.22
Nodes (10): Face Scan, Keychain Print Token, Photo Check Endpoint, Photo Print, App-wide Print Job, Print Server, Print Stub Server, project.yml (XcodeGen) (+2 more)

### Community 75 - "print stub"
Cohesion: 0.24
Nodes (5): cube_stl(), is_upload_name(), Job, parse_multipart(), split_mode()

### Community 76 - "README"
Cohesion: 0.25
Nodes (9): AR Quick Look, Online Sharing, R2 Bucket (lidar-scan-share-models), Share Worker, Three.js, Upload API (POST /api/upload), Upload Token, Share Viewer (+1 more)

### Community 77 - "ci"
Cohesion: 0.22
Nodes (8): concurrency, cancel-in-progress, group, name, on, pull_request, push, branches

### Community 78 - "MarchingCubes"
Cohesion: 0.56
Nodes (5): caseIndexForCell(), cornerOffset(), marchingCubesCount(), marchingCubesFill(), valueIndex()

### Community 80 - "PrintService"
Cohesion: 0.22
Nodes (9): PrintError, .errorDescription, invalidBaseURL, jobFailed, lostContact, server, serverChanged, unexpectedResponse (+1 more)

### Community 81 - "project"
Cohesion: 0.22
Nodes (8): iOS, name, options, bundleIdPrefix, createIntermediateGroups, deploymentTarget, settings, targets

### Community 82 - "worker.test"
Cohesion: 0.25
Nodes (3): binarySTLFixture, glbFixture, usdzFixture

### Community 83 - "OnDeviceModelStoreTests"
Cohesion: 0.29
Nodes (3): Failure, invalidMesh, OnDeviceModelStoreTests

### Community 84 - "ObjectScanView"
Cohesion: 0.25
Nodes (7): Phase, capturing, checking, done, failed, preparing, reconstructing

### Community 86 - "project"
Cohesion: 0.25
Nodes (8): config, targets, archive, build, test, schemes, LidarScanner, targets

### Community 87 - "project"
Cohesion: 0.25
Nodes (8): target, dependencies, platform, settings, sources, type, dependencies, LidarScannerTests

### Community 88 - "README"
Cohesion: 0.25
Nodes (8): depth.raw, depth_smoothed.raw, gps.jsonl, imu.jsonl, metadata.jsonl, poseSegment, Sensor Recording Bundle (format version 2), summary.json

### Community 91 - "project"
Cohesion: 0.29
Nodes (7): path, info, platform, settings, sources, type, LidarScanner

### Community 92 - "README"
Cohesion: 0.29
Nodes (7): ARKit, AVFoundation, Core Location, Core Motion, Object Distance, Sensor Recording, Vision

### Community 93 - "print stub"
Cohesion: 0.38
Nodes (5): check_face(), intrinsics(), matrix(), text(), check_face_view()

### Community 95 - "OnDeviceTripoSR & SketchImageProcessor"
Cohesion: 0.33
Nodes (4): CoreImage.CIFilterBuiltins, CoreML, os, Vision

### Community 97 - "OnDeviceTripoSR"
Cohesion: 0.33
Nodes (6): State, downloading, failed, installing, missing, ready

### Community 98 - "OnDeviceTripoSR"
Cohesion: 0.33
Nodes (6): Failure, .errorDescription, modelsMissing, noObject, noSurface, unreadablePhoto

### Community 99 - "PointCloudWriter"
Cohesion: 0.33
Nodes (6): ExportError, .errorDescription, invalidCoordinates, invalidSidecar, lasRange, noPoints

### Community 100 - "PrintJobManager"
Cohesion: 0.40
Nodes (3): OnDeviceInput, photo, sketch

### Community 105 - "SketchImageProcessor"
Cohesion: 0.40
Nodes (4): Failure, .errorDescription, noDrawing, unreadablePhoto

### Community 106 - "project"
Cohesion: 0.40
Nodes (5): platform, settings, sources, type, LidarScannerUITests

### Community 107 - "README"
Cohesion: 0.50
Nodes (5): Marching Cubes Metal Kernel, Metal, Offline Photo Print, Sketch to 3D, TripoSR CoreML Models

### Community 108 - "SensorRecordView"
Cohesion: 0.50
Nodes (4): Phase, idle, recording, saving

## Knowledge Gaps
- **261 isolated node(s):** `CoreGraphics`, `.depthData`, `.hasLiDAR`, `Security`, `.isSupported` (+256 more)
  These have ≤1 connection - possible missing edges or undocumented components. (Counts symbols only; 597 node(s) total have ≤1 connection when file, concept and rationale nodes are included.)
- **25 thin communities (<3 nodes) omitted from report** — run `graphify query` to explore isolated nodes.

## Suggested Questions
_Questions this graph is uniquely positioned to answer:_

- **Why does `URL` connect `PointCloudExporter & PrintService` to `PrintServiceTests`, `SpaceScanView & SpaceScanUpright`, `SketchImageProcessorTests & SketchImageProcessor`, `PointCloudWriter`, `SensorRecordView`, `PrintJobManager & PrintServiceTests`, `PrintJobManager`, `ScanShareService`, `PrintService`, `ScanStoreTests & ScanStore`, `SpaceScanCapture`, `PrintService`, `RoomScanView`, `SensorRecording`, `OnDeviceTripoSR`, `PrintJobManager`, `ScansListView & ScanStore`, `STLExporter`, `SensorRecordingTests`, `RoomPlanExporter`, `OnDeviceTripoSR`, `ActivityView`, `ObjectScanView`, `ModelGapView`, `PrintService`, `ObjectScanView`, `ScanStore`, `PrintService`, `PrintService`, `SpaceScanCapture`, `PrintableMesh & PrintService`, `OnlineShareButton & PhotoPrintView`, `ScansListView`, `STLPreview`, `SensorRecording`, `PrintService`, `OnDeviceTripoSR`, `ObjectScanView`, `MeshHoleFinderTests`, `SensorRecording`?**
  _High betweenness centrality (0.275) - this node is a cross-community bridge._
- **Are the 28 inferred relationships involving `PrintJobManager` (e.g. with `.body()` and `.show()`) actually correct?**
  _`PrintJobManager` has 28 INFERRED edges - model-reasoned connections that need verification._
- **What connects `CoreGraphics`, `.depthData`, `.hasLiDAR` to the rest of the system?**
  _261 weakly-connected nodes found - possible documentation gaps or missing edges._
- **Should `LidarScannerUITests` be split into smaller, more focused modules?**
  _Cohesion score 0.07934175727299442 - nodes in this community are weakly interconnected._
- **Why does `Data` connect `PrintService` to `LidarScannerUITests`, `PrintServiceTests`, `SpaceScanView & SpaceScanUpright`, `SketchImageProcessorTests & SketchImageProcessor`, `PhotoPrintView`, `PointCloudWriter`, `ScanShareService`, `PrintService`, `ScanStoreTests & ScanStore`, `PrintService`, `PrintableMesh & OnDeviceMeshTests`, `PrintJobManager`, `STLExporter`, `RoomPlanExporter`, `OnDeviceTripoSR`, `FaceCaptureTests`, `DepthCapture & PrintServiceTests`, `PrintService`, `PrintableMesh & PrintService`, `FaceCapture`, `STLPreview`, `PrintJobManager`?**
  _High betweenness centrality (0.106) - this node is a cross-community bridge._
- **Are the 2 inferred relationships involving `PrintServiceTests` (e.g. with `CameraIntrinsics` and `DepthCapture`) actually correct?**
  _`PrintServiceTests` has 2 INFERRED edges - model-reasoned connections that need verification._
- **Should `ObjectDistanceView & ObjectDepth` be split into smaller, more focused modules?**
  _Cohesion score 0.05913461538461538 - nodes in this community are weakly interconnected._