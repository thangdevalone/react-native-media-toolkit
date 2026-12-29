# Video compression regressions

Both native implementations consume the same 25 range cases in
`tests/fixtures/video-trim-ranges.tsv`. These cover omitted and one-sided bounds,
explicit zero, a full range, empty and reversed ranges, negative and out-of-bounds
values, unknown duration, non-finite values, and a sub-millisecond range.

Android runs the contract through JUnit as part of `yarn example build:android`.
To run only that test after generating the example Android project:

```sh
cd example/android
./gradlew :react-native-media-toolkit:testDebugUnitTest
```

The iOS CI job compiles the production Foundation helpers and runs the shared
range contract plus five file-content checks for the compression fallback.
On macOS, run from the repository root:

```sh
swiftc ios/VideoTrimRange.swift ios/VideoCompressionFallback.swift tests/native/swift/main.swift -o /tmp/video-compression-tests
/tmp/video-compression-tests tests/fixtures/video-trim-ranges.tsv
```

The fallback checks use a larger encoded output with different contents from
the source. A trimmed export must retain the output bytes, while an untrimmed,
unmuted export can still revert to the smaller source. Muted and already-smaller
outputs must retain their bytes as well.

These tests do not exercise device codecs. For an end-to-end check, compress a
middle range of a local clip on iOS using an explicit bitrate large enough that
the encoded range exceeds the source size and `muteAudio: false`; confirm the
output still contains only the selected range. Repeat with the preset pipeline,
one-sided ranges, and `targetSizeInMB` on iOS and Android.

# LUT regressions

`tests/native/lut/main.swift` runs the production `MediaFilters.applyLUT` on solid
colours. It checks that a LUT gives the same colour on every frame, not only the
first, and that concurrent exports sharing a LUT do not receive each other's frames.
It also checks that a missing, unreachable, unreadable or wrongly sized LUT fails
with an error instead of being skipped. On Android, `LutCubeTest` covers how the LUT
image is read; it runs with the other unit tests.
It builds for Mac Catalyst, so no simulator is needed. On an Apple silicon Mac, run
from the repository root:

```sh
SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -swift-version 5 -sdk "$SDK" -target arm64-apple-ios17.0-macabi \
  -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" \
  ios/MediaFilters.swift ios/MediaToolkitErrors.swift tests/native/lut/main.swift -o /tmp/lut-tests
/tmp/lut-tests
```

# Audio in explicit-bitrate compression

`tests/native/compress-audio/main.swift` runs the production `VideoProcessor.compressVideo`
with a `bitrate` on clips it generates. It checks that the output keeps every audio
sample of the source, that a trimmed export keeps the audio of the selected range,
that `muteAudio` still removes it, and that audio which can't be copied to an `.mp4`
(µ-law) fails with an error instead of being dropped. It also builds for Mac Catalyst:

```sh
SDK="$(xcrun --sdk macosx --show-sdk-path)"
xcrun swiftc -swift-version 5 -sdk "$SDK" -target arm64-apple-ios17.0-macabi \
  -Fsystem "$SDK/System/iOSSupport/System/Library/Frameworks" \
  ios/VideoProcessor.swift ios/MediaFilters.swift ios/MediaToolkitErrors.swift \
  ios/VideoTrimRange.swift ios/VideoCompressionFallback.swift \
  tests/native/compress-audio/main.swift -o /tmp/compress-audio-tests
/tmp/compress-audio-tests
```
