# Screenshot development

Install matching Chrome and ChromeDriver binaries. From the repository root:

```sh
flutter build web --release --no-wasm-dry-run --no-web-resources-cdn --target=integration_test/screenshot_test.dart
dart run tool/capture_screenshots.dart --output /tmp/mm-screenshots --gallery /tmp/mm-gallery
```

Use `--chrome-binary` and `--chromedriver` to override executable paths, or
`--profiles=phoneScreenshots --themes=store` for a quick capture. `--jobs`
controls concurrency; `--gallery-only` assembles existing captures.

The Dart launcher serves one compiled web fixture and creates isolated ChromeDriver
sessions. Each session uses Flutter's official extended integration-test driver;
the fixture controls navigation, sample data and screenshot timing. The launcher
avoids rebuilding the same fixture for every viewport (`flutter drive` does not
support reusing a prebuilt web app). Status-bar compositing, PNG validation and
gallery assembly are also Dart. The capture output contains the eight store
screenshots and nineteen full screenshots per profile/theme.

