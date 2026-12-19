# UAPG Notes (example app)

A Flutter app (Android and iOS from one Dart codebase) that joins a UAPG gateway through the [Mobile Extension](../../../spec/mobile/README.md). See [../README.md](../README.md) for how to run it.

- `lib/main.dart`: pair, announce the card, run invocations with a confirmation dialog, talk to a gateway agent (streamed), rotate the device key.
- `lib/platform.dart`: the platform channels: the Android Keystore device key with key attestation, App Attest, and App Intents calling back into Dart.
- `android/app/src/main/kotlin/.../MainActivity.kt`: Keystore key creation (`setAttestationChallenge`), signing and deletion.
- `ios/Runner/AppDelegate.swift`: `CreateNoteIntent` and its App Shortcut (iOS 16+), and App Attest (`DCAppAttestService`). The deployment target is iOS 15.0.
- The iOS team id in the card (`ABCDE12345`) is a placeholder.
- `integration_test/`: the on-device check that `../device_e2e.sh` runs.
- Network settings for development: `android/app/src/debug/AndroidManifest.xml` allows plain HTTP in debug builds only; `ios/Runner/Info.plist` allows plain HTTP to local addresses only (`NSAllowsLocalNetworking`).
