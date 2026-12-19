// Platform pieces of the bridge (spec/mobile/README.md §8.2, §8.3):
// a Keystore-held device key with key attestation on Android, App Attest on
// iOS, and the App Intent entry point. Each falls back quietly where the
// platform cannot do it (simulators, desktop tests).
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:uapg_bridge/uapg_bridge.dart';

/// A P-256 key in Android Keystore, generated with the attestation
/// challenge; its certificate chain is the "android-key" evidence.
class KeystoreKey implements DeviceKey {
  static const _channel = MethodChannel('uapg/device_key');

  final String alias;
  final Map<String, String> _jwk;

  /// The attestation chain, leaf first, base64 DER.
  final List<String> chain;

  KeystoreKey._(this.alias, this._jwk, this.chain);

  /// Null where there is no Keystore (iOS, tests) or it refuses.
  static Future<KeystoreKey?> create(String alias, List<int> challenge) async {
    try {
      final r = await _channel.invokeMapMethod<String, Object?>('create', {
        'alias': alias,
        'challenge': Uint8List.fromList(challenge),
      });
      if (r == null) return null;
      return KeystoreKey._(
        alias,
        {
          'kty': 'EC',
          'crv': 'P-256',
          'x': b64(r['x'] as Uint8List),
          'y': b64(r['y'] as Uint8List),
        },
        [for (final c in r['chain'] as List) base64.encode(c as Uint8List)],
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Map<String, Object?> get evidence => {
    'format': 'android-key',
    'chain': chain,
  };

  @override
  String get alg => 'ES256';

  @override
  Future<Map<String, String>> publicJwk() async => _jwk;

  @override
  Future<List<int>> sign(List<int> data) async {
    final der = await _channel.invokeMethod<Uint8List>('sign', {
      'alias': alias,
      'data': Uint8List.fromList(data),
    });
    return ecdsaDerToRaw(der!);
  }
}

/// App Attest evidence for [challenge], or null where unsupported.
Future<Map<String, Object?>?> appAttest(List<int> challenge) async {
  const channel = MethodChannel('uapg/app_attest');
  try {
    final hash = Sha256().toSync().hashSync(challenge).bytes;
    final r = await channel.invokeMapMethod<String, Object?>('attest', {
      'clientDataHash': Uint8List.fromList(hash),
    });
    if (r == null) return null;
    return {
      'format': 'apple-appattest',
      'keyId': r['keyId'],
      'attestation': base64.encode(r['attestation'] as Uint8List),
    };
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// Route the iOS App Intent (CreateNoteIntent) to [createNote].
void listenForIntents(Future<String> Function(String title) createNote) {
  const MethodChannel('uapg/intents').setMethodCallHandler((call) async {
    if (call.method != 'createNote') throw MissingPluginException();
    final title = (call.arguments as Map)['title'] as String;
    return {'noteId': await createNote(title)};
  });
}
