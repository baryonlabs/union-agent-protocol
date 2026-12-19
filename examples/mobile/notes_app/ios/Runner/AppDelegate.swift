import AppIntents
import DeviceCheck
@preconcurrency import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "UapgNotes") else { return }
    let messenger = registrar.messenger()
    if #available(iOS 16.0, *) {
      NotesBridge.shared.channel = FlutterMethodChannel(
        name: "uapg/intents", binaryMessenger: messenger)
    }
    AppAttest.register(messenger)
  }
}

// MARK: - App Intents (spec/mobile/README.md §3.1: binding kind "appintent")
//
// The card's createNote function is also an App Intent, so Siri, Shortcuts
// and Spotlight can run it. Both paths end in the same Dart handler, reached
// through the "uapg/intents" channel. iOS discovers these intents from the
// app's build-time metadata; no other app can list or call them (see
// docs/research.md), which is why the UAPG bridge exists.

@available(iOS 16.0, *)
enum NotesError: Error, CustomLocalizedStringResourceConvertible {
  case appNotReady, failed

  var localizedStringResource: LocalizedStringResource {
    switch self {
    case .appNotReady: return "UAPG Notes is not ready yet."
    case .failed: return "The note could not be created."
    }
  }
}

@available(iOS 16.0, *)
final class NotesBridge {
  static let shared = NotesBridge()
  var channel: FlutterMethodChannel?

  func createNote(title: String) async throws -> String {
    guard let channel = channel else { throw NotesError.appNotReady }
    return try await withCheckedThrowingContinuation { cont in
      DispatchQueue.main.async { [channel] in
        channel.invokeMethod("createNote", arguments: ["title": title]) { reply in
          if let m = reply as? [String: Any], let id = m["noteId"] as? String {
            cont.resume(returning: id)
          } else {
            cont.resume(throwing: NotesError.failed)
          }
        }
      }
    }
  }
}

@available(iOS 16.0, *)
struct CreateNoteIntent: AppIntent {
  static var title: LocalizedStringResource = "Create note"
  static var description = IntentDescription("Create a note with a title in UAPG Notes.")
  // The Flutter engine runs in the app, so open it to run the handler.
  static var openAppWhenRun = true

  @Parameter(title: "Title")
  var title: String

  func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    // Changes data: ask first, as the card's `confirmation: device` says.
    try await requestConfirmation(result: .result(dialog: "Create the note \"\(title)\"?"))
    let id = try await NotesBridge.shared.createNote(title: title)
    return .result(value: id, dialog: "Created \"\(title)\".")
  }
}

@available(iOS 16.0, *)
struct NotesShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: CreateNoteIntent(),
      phrases: ["Create a note in \(.applicationName)"]
    )
  }
}

// MARK: - App Attest (spec §8.3, format "apple-appattest")
//
// "uapg/app_attest" attest(clientDataHash) -> {keyId, attestation} or nil
// where App Attest is unavailable (simulators, some devices). The App Attest
// key is separate from the device key; the challenge names the device key.

enum AppAttest {
  static func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "uapg/app_attest", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "attest",
        let args = call.arguments as? [String: Any],
        let hash = args["clientDataHash"] as? FlutterStandardTypedData
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard #available(iOS 14.0, *), DCAppAttestService.shared.isSupported else {
        result(nil)
        return
      }
      let service = DCAppAttestService.shared
      service.generateKey { keyId, error in
        guard let keyId = keyId else {
          result(FlutterError(code: "app_attest", message: error?.localizedDescription, details: nil))
          return
        }
        service.attestKey(keyId, clientDataHash: hash.data) { attestation, error in
          guard let attestation = attestation else {
            result(FlutterError(code: "app_attest", message: error?.localizedDescription, details: nil))
            return
          }
          result(["keyId": keyId, "attestation": FlutterStandardTypedData(bytes: attestation)])
        }
      }
    }
  }
}
