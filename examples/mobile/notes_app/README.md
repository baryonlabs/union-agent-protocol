# UAPG Notes (example app)

A Flutter app (Android and iOS from one Dart codebase) that joins a UAPG gateway through the [Mobile Extension](../../../spec/mobile/README.md). See [../README.md](../README.md) for how to run it.

- `lib/main.dart`: pair, announce the card, run invocations with a confirmation dialog, talk to a gateway agent.
- `integration_test/`: the on-device check that `../device_e2e.sh` runs.
- Network settings for development: `android/app/src/debug/AndroidManifest.xml` allows plain HTTP in debug builds only; `ios/Runner/Info.plist` allows plain HTTP to local addresses only (`NSAllowsLocalNetworking`).
