# AI PocketScribe for Android and iOS

The Flutter app records quick notes and meetings, queues uploads while offline,
and syncs the library and to-dos with your AI PocketScribe server. It uses the
same account as the web dashboard.

## Run on a device

Install Flutter 3.47.2 with Dart 3.13 or newer. Building for Android also
requires the Android SDK and Java 17. Building for iOS requires macOS and Xcode.

```bash
cd app
flutter pub get
flutter devices
flutter run
```

Enter your backend’s URL and your dashboard credentials on the sign-in screen.
On a physical device, use your server’s HTTPS URL or an address reachable on
your local network. See the [home-server setup](../docs/SETUP_GUIDE.md).

## Tests

From the `app/` directory, run the formatting, analysis, and test commands on a
host with Flutter and Git installed.

```bash
dart format --set-exit-if-changed .
flutter analyze --fatal-infos --fatal-warnings
flutter test
```

With the backend's Python dependencies installed, run
`bash scripts/run-flutter-e2e.sh` from the repository root. It starts an
isolated backend with mock engines and exercises sign-in, capture, upload,
to-dos, and sign-out.

## Release builds

On Android, create an APK with `flutter build apk --release` or an app bundle
with `flutter build appbundle --release`. For release signing, use your own
untracked `android/key.properties` or these environment variables.

```text
ANDROID_KEYSTORE_PATH
ANDROID_KEYSTORE_PASSWORD
ANDROID_KEY_ALIAS
ANDROID_KEY_PASSWORD
```

Set `REQUIRE_RELEASE_SIGNING=true` to require your own signing credentials. By
default, local builds can fall back to the debug key. For a test build that can
sit next to the standard app, use `flutter build apk --release -PpsTestBuild=true`.

On macOS, use `flutter build ios --release --no-codesign` for an unsigned
build. Installing on a device requires an Apple development team and signing
configuration in Xcode.

The Android application ID and iOS bundle ID are `org.pocketscribe.app`.
The bundled fonts ship with their SIL Open Font License texts for
[IBM Plex Mono](assets/fonts/IBMPlexMono-OFL.txt) and
[Space Grotesk](assets/fonts/SpaceGrotesk-OFL.txt).
