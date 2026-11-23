# ActivityZoom

Minimal iOS 17+ app around `ActivitySemanticZoom.swift`. No dependencies, no assets.

## Run

Open `ActivityZoom.xcodeproj` (Xcode 16+), pick an iPhone simulator, ⌘R.

On a device: Signing & Capabilities → choose your Team and change the bundle id
(`com.example.ActivityZoom`).

Command line:

```sh
xcodebuild -project ActivityZoom.xcodeproj -scheme ActivityZoom \
  -destination 'generic/platform=iOS Simulator' build
```

## Layout

```
ActivityZoom/
  ActivityZoomApp.swift        @main, WindowGroup { ActivityZoomDemo() }
  ActivitySemanticZoom.swift   the prototype, unchanged
```

The source folder is a synchronized group: any `.swift` file dropped into
`ActivityZoom/` is compiled without editing the project file.

Swift language mode is 5 (minimal concurrency checking) so the prototype
compiles as-is; switch `SWIFT_VERSION` to 6 when it's ready for strict checking.
