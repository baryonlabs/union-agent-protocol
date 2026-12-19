/// Reference bridge for the UAPG Mobile Extension (spec/mobile/README.md).
///
/// Pure Dart, so the same code runs in a Flutter app (Android, iOS) and in
/// tests or a command-line tool. The app supplies [FunctionHandler]s for the
/// functions its Mobile App Card declares; on Android a handler would call
/// the app's own AppFunction (no EXECUTE_APP_FUNCTIONS permission is needed
/// for the app's own package), on iOS the same code its App Intent runs.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

/// What a handler returns for one invocation.
sealed class Outcome {
  const Outcome();
}

/// The function ran. [result] is its JSON output.
class Completed extends Outcome {
  final Object? result;
  const Completed([this.result]);
}

/// The user declined on the phone.
class Declined extends Outcome {
  const Declined();
}

/// The function failed with a machine-readable [code].
class Failed extends Outcome {
  final String code;
  final String message;
  const Failed(this.code, [this.message = '']);
}

/// Runs one invocation. [confirm] asks the user (the app's own dialog, or
/// the platform's confirmation) and returns whether they approved.
typedef FunctionHandler = Future<Outcome> Function(
    Invocation invocation, Future<bool> Function(String prompt) confirm);

/// An invocation the gateway sent (spec §6.3).
class Invocation {
  final String id;
  final String appRef;
  final String function;
  final Map<String, Object?> arguments;
  final String argumentsHash;
  final DateTime deadline;
  final String? url;
  final String confirmation;
  final String? approvedBy;

  Invocation.fromJson(Map<String, Object?> j)
      : id = j['invocationId'] as String,
        appRef = j['appRef'] as String,
        function = j['function'] as String,
        arguments = (j['arguments'] as Map).cast<String, Object?>(),
        argumentsHash = j['argumentsHash'] as String? ?? '',
        deadline = DateTime.parse(j['deadline'] as String),
        url = j['url'] as String?,
        confirmation = j['confirmation'] as String? ?? 'none',
        approvedBy = j['approvedBy'] as String?;

  bool get expired => DateTime.now().toUtc().isAfter(deadline);
}

/// A JSON-RPC error from the gateway.
class GatewayError implements Exception {
  final int code;
  final String message;
  final Object? data;
  GatewayError(this.code, this.message, [this.data]);
  @override
  String toString() => 'GatewayError($code, $message)';
}

/// The key a device signs requests and receipts with (spec §8.2).
///
/// [SoftwareEd25519Key] is pure Dart. A production app should use a P-256
/// key in Android Keystore or the Secure Enclave (ES256), through a platform
/// channel; the Flutter example does on Android, where the same key also
/// carries the Keystore attestation (spec §8.3).
abstract class DeviceKey {
  /// `EdDSA` or `ES256`.
  String get alg;

  /// The public JWK (no private members).
  Future<Map<String, String>> publicJwk();

  /// A raw JWS signature of [data]: 64 bytes `r‖s` for ES256.
  Future<List<int>> sign(List<int> data);
}

class SoftwareEd25519Key implements DeviceKey {
  final SimpleKeyPair keyPair;
  SoftwareEd25519Key(this.keyPair);

  static Future<SoftwareEd25519Key> generate() async =>
      SoftwareEd25519Key(await Ed25519().newKeyPair());

  @override
  String get alg => 'EdDSA';

  @override
  Future<Map<String, String>> publicJwk() async {
    final pub = await keyPair.extractPublicKey();
    return {'kty': 'OKP', 'crv': 'Ed25519', 'x': b64(pub.bytes)};
  }

  @override
  Future<List<int>> sign(List<int> data) async =>
      (await Ed25519().sign(data, keyPair: keyPair)).bytes;
}

/// Produces attestation evidence (spec §8.3) for registering [jwk], or null
/// when the platform cannot attest (e.g. a simulator). [purpose] is `pair`
/// or `rotate` and [binding] the value the challenge binds to; build the
/// challenge with [attestChallenge]: with the key for App Attest and Play
/// Integrity, without it for Android key attestation (where the key was
/// generated with that challenge).
typedef Attester = Future<Map<String, Object?>?> Function(
    String purpose, String binding, Map<String, String> jwk);

/// The device's pairing state. Persist it (secure storage) to stay paired.
class Pairing {
  final String deviceId;
  final String token;
  Pairing(this.deviceId, this.token);
}

class UapgBridge {
  /// `https://<gateway>/uapg/mobile/rpc`.
  final Uri endpoint;
  final http.Client _http;

  /// The device key; replaced by [rotateKey].
  DeviceKey key;
  Pairing? pairing;

  /// What the gateway said about this device's attestation, if anything.
  Map<String, Object?>? attestation;
  int _id = 0;

  UapgBridge(this.endpoint, this.key, {http.Client? client, this.pairing})
      : _http = client ?? http.Client();

  static Future<DeviceKey> newKey() => SoftwareEd25519Key.generate();

  Future<Map<String, String>> publicJwk() => key.publicJwk();

  // --- methods (spec §6) -------------------------------------------------

  /// Pair with a code the gateway owner shows. [app] is the app ref this
  /// bridge runs in (`android:<package>`, `ios:<TEAMID.bundle>`); with an
  /// [attester] the pairing carries attestation evidence for it.
  Future<Pairing> pair(String code,
      {String name = '',
      String platform = 'android',
      String? app,
      Attester? attester}) async {
    final jwk = await publicJwk();
    final evidence = (attester != null && app != null)
        ? await attester('pair', codeBinding(code), jwk)
        : null;
    final r = await call(
        'mobile/pair',
        {
          'code': code,
          'device': {'name': name, 'platform': platform},
          'publicKey': jwk,
          if (app != null) 'app': app,
          if (evidence != null) 'attestation': evidence,
        },
        auth: false);
    final p = Pairing(r['deviceId'] as String, r['token'] as String);
    pairing = p;
    attestation = (r['attestation'] as Map?)?.cast<String, Object?>();
    return p;
  }

  /// Replace the device key (spec §6.6). The request is signed with the
  /// current key; [newKey] signs a proof that it holds the new one. On
  /// success the bridge uses the new key and token.
  Future<void> rotateKey(DeviceKey newKey,
      {String? app, Attester? attester}) async {
    final p = pairing ?? (throw StateError('not paired'));
    final newJwk = await newKey.publicJwk();
    final proof = await _jwsWith(newKey, {
      'typ': 'uapg-key-rotate+jwt',
      'jwk': newJwk,
    }, {
      'deviceId': p.deviceId,
      'jkt': jwkThumbprint(await publicJwk()),
      'iat': _now(),
    });
    final evidence =
        attester != null ? await attester('rotate', p.deviceId, newJwk) : null;
    final r = await call('mobile/key.rotate', {
      'publicKey': newJwk,
      'keyProof': proof,
      if (app != null) 'app': app,
      if (evidence != null) 'attestation': evidence,
    });
    key = newKey;
    pairing = Pairing(p.deviceId, r['token'] as String);
    attestation =
        (r['attestation'] as Map?)?.cast<String, Object?>() ?? attestation;
  }

  Future<Map<String, Object?>> announce(List<Map<String, Object?>> cards) =>
      call('mobile/announce', {'cards': cards});

  Future<List<Invocation>> poll({int waitMs = 25000}) async {
    final r = await call('mobile/poll', {'waitMs': waitMs});
    return (r['invocations'] as List)
        .map((j) => Invocation.fromJson((j as Map).cast<String, Object?>()))
        .toList();
  }

  Future<Map<String, Object?>> update(String invocationId, String status,
          {Object? result,
          Map<String, String>? error,
          String? message,
          String? receipt}) =>
      call('mobile/update', {
        'invocationId': invocationId,
        'status': status,
        if (result != null) 'result': result,
        if (error != null) 'error': error,
        if (message != null) 'message': message,
        if (receipt != null) 'receipt': receipt,
      });

  Future<List<Map<String, Object?>>> agents() async {
    final r = await call('mobile/agent.list', {});
    return (r['agents'] as List)
        .map((a) => (a as Map).cast<String, Object?>())
        .toList();
  }

  /// Send [text] to a gateway agent (e.g. llm-os) and return its reply text.
  Future<String> ask(String agent, String text,
      {String? contextId,
      List<Map<String, Object?>> history = const []}) async {
    final r = await call('mobile/agent.send', {
      'agent': agent,
      if (contextId != null) 'contextId': contextId,
      'history': history,
      'message': {
        'role': 'user',
        'parts': [
          {'text': text}
        ]
      },
    });
    final parts = ((r['message'] as Map)['parts'] as List).cast<Map>();
    return parts
        .where((p) => p['text'] is String)
        .map((p) => p['text'])
        .join('\n');
  }

  /// Like [ask], but the reply arrives in pieces (spec §6.5, server-sent
  /// events): [onDelta] gets each piece; the result is the whole reply. A
  /// gateway that does not stream answers at once, and [onDelta] gets it
  /// whole.
  Future<String> askStreaming(String agent, String text,
      {required void Function(String delta) onDelta,
      String? contextId,
      List<Map<String, Object?>> history = const []}) async {
    final p = pairing ?? (throw StateError('not paired'));
    final body = jsonEncode({
      'jsonrpc': '2.0',
      'id': ++_id,
      'method': 'mobile/agent.send',
      'params': {
        'agent': agent,
        'stream': true,
        if (contextId != null) 'contextId': contextId,
        'history': history,
        'message': {
          'role': 'user',
          'parts': [
            {'text': text}
          ]
        },
      }
    });
    final req = http.Request('POST', endpoint)
      ..headers.addAll({
        'content-type': 'application/json',
        'accept': 'application/json, text/event-stream',
        'authorization': 'Bearer ${p.token}',
        'dpop': await requestProof(body, p.token),
      })
      ..body = body;
    final resp = await _http.send(req);
    if (resp.statusCode != 200) {
      throw GatewayError(-32000, 'HTTP ${resp.statusCode}');
    }

    Map<String, Object?>? last;
    if ((resp.headers['content-type'] ?? '').contains('text/event-stream')) {
      await for (final line in resp.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (!line.startsWith('data:')) continue;
        final m = jsonDecode(line.substring(5).trim()) as Map<String, Object?>;
        if (m['method'] == 'mobile/agent.delta') {
          onDelta(((m['params'] as Map)['text'] as String?) ?? '');
        } else {
          last = m;
        }
      }
    } else {
      last =
          jsonDecode(await resp.stream.bytesToString()) as Map<String, Object?>;
    }
    final err = last?['error'];
    if (err is Map) {
      throw GatewayError(err['code'] as int, err['message'] as String? ?? '');
    }
    final result = (last?['result'] as Map?) ??
        (throw GatewayError(-32000, 'no response'));
    final reply = ((result['message'] as Map)['parts'] as List)
        .cast<Map>()
        .where((x) => x['text'] is String)
        .map((x) => x['text'] as String)
        .join('\n');
    if (resp.headers['content-type']?.contains('text/event-stream') != true) {
      onDelta(reply);
    }
    return reply;
  }

  Future<void> bye() async {
    await call('mobile/bye', {});
    pairing = null;
  }

  // --- running invocations ----------------------------------------------

  /// Poll once and run what arrives. Device-confirmed functions report the
  /// user's decision as a signed receipt (spec §8.2).
  Future<List<Invocation>> serveOnce(Map<String, FunctionHandler> handlers,
      Future<bool> Function(String prompt) confirm,
      {int waitMs = 25000}) async {
    final invs = await poll(waitMs: waitMs);
    for (final inv in invs) {
      await _run(inv, handlers, confirm);
    }
    return invs;
  }

  /// Serve until [stop] completes. Network errors back off and retry.
  Future<void> serve(Map<String, FunctionHandler> handlers,
      Future<bool> Function(String prompt) confirm,
      {required Future<void> stop}) async {
    var stopped = false;
    unawaited(stop.then((_) => stopped = true));
    var backoff = 1;
    while (!stopped) {
      try {
        await serveOnce(handlers, confirm);
        backoff = 1;
      } on GatewayError {
        rethrow;
      } catch (_) {
        await Future.delayed(Duration(seconds: backoff));
        backoff = backoff < 30 ? backoff * 2 : 30;
      }
    }
  }

  Future<void> _run(Invocation inv, Map<String, FunctionHandler> handlers,
      Future<bool> Function(String prompt) confirm) async {
    // Never run what the deadline has passed for (spec §6.3).
    if (inv.expired) return;
    final handler = handlers[inv.function];
    if (handler == null) {
      await update(inv.id, 'failed',
          error: {'code': 'not_found', 'message': inv.function});
      return;
    }

    String? decision;
    Future<bool> recordingConfirm(String prompt) async {
      final ok = await confirm(prompt);
      decision = ok ? 'approved' : 'declined';
      return ok;
    }

    final outcome = await handler(inv, recordingConfirm);
    final receipt = decision == null ? null : await signReceipt(inv, decision!);
    switch (outcome) {
      case Completed(:final result):
        await update(inv.id, 'completed',
            result: result ?? {}, receipt: receipt);
      case Declined():
        await update(inv.id, 'rejected', receipt: receipt);
      case Failed(:final code, :final message):
        await update(inv.id, 'failed',
            error: {'code': code, 'message': message});
    }
  }

  // --- signing ------------------------------------------------------------

  /// An approval receipt (spec §8.2). Checks the gateway's arguments hash
  /// against the arguments the user was shown before signing it.
  Future<String> signReceipt(Invocation inv, String decision) async {
    final mine = argumentsHash(inv.arguments);
    if (inv.argumentsHash.isNotEmpty && mine != inv.argumentsHash) {
      throw StateError('argumentsHash does not match the arguments shown');
    }
    return _jws({
      'typ': 'uapg-receipt+jwt'
    }, {
      'invocationId': inv.id,
      'argumentsHash': mine,
      'decision': decision,
      'iat': _now(),
    });
  }

  Future<String> requestProof(String body, String token) async => _jws({
        'typ': 'dpop+jwt',
        'jwk': await publicJwk(),
      }, {
        'jti': b64(List<int>.generate(12, (_) => _rand.nextInt(256))),
        'htm': 'POST',
        // RFC 9449 htu: the URL without query and fragment.
        'htu': '${endpoint.scheme}://${endpoint.authority}${endpoint.path}',
        'iat': _now(),
        'ath': await digest(utf8.encode(token)),
        'bh': await digest(utf8.encode(body)),
      });

  Future<String> _jws(
          Map<String, Object?> header, Map<String, Object?> claims) =>
      _jwsWith(key, header, claims);

  Future<String> _jwsWith(DeviceKey k, Map<String, Object?> header,
      Map<String, Object?> claims) async {
    final h = {...header, 'alg': k.alg};
    final input =
        '${b64(utf8.encode(jsonEncode(h)))}.${b64(utf8.encode(jsonEncode(claims)))}';
    final sig = await k.sign(utf8.encode(input));
    return '$input.${b64(sig)}';
  }

  // --- transport ------------------------------------------------------------

  Future<Map<String, Object?>> call(String method, Map<String, Object?> params,
      {bool auth = true}) async {
    final body = jsonEncode(
        {'jsonrpc': '2.0', 'id': ++_id, 'method': method, 'params': params});
    final headers = {'content-type': 'application/json'};
    if (auth) {
      final p = pairing ?? (throw StateError('not paired'));
      headers['authorization'] = 'Bearer ${p.token}';
      headers['dpop'] = await requestProof(body, p.token);
    }
    final resp = await _http.post(endpoint, headers: headers, body: body);
    if (resp.statusCode != 200) {
      throw GatewayError(-32000, 'HTTP ${resp.statusCode}');
    }
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, Object?>;
    final err = j['error'];
    if (err is Map) {
      throw GatewayError(
          err['code'] as int, err['message'] as String? ?? '', err['data']);
    }
    return (j['result'] as Map).cast<String, Object?>();
  }
}

// --- helpers shared with the gateway (Uapg.Mobile.Proof) ---------------------

final _rand = Random.secure();

int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

String b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

Future<String> digest(List<int> data) async =>
    b64((await Sha256().hash(data)).bytes);

/// Canonical JSON (object keys sorted, no whitespace), as the gateway uses
/// for `argumentsHash`. Keys are compared as strings; keep argument keys
/// ASCII so Dart (UTF-16) and the gateway (UTF-8) sort them the same way.
String canonicalJson(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => k.toString()).toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(canonicalJson).join(',')}]';
  return jsonEncode(v);
}

/// An ECDSA signature in DER (`SEQUENCE { r INTEGER, s INTEGER }`, what
/// Android's SHA256withECDSA returns) as the 64-byte `r‖s` JWS uses.
List<int> ecdsaDerToRaw(List<int> der) {
  var i = 0;
  int readLen() {
    var n = der[i++];
    if (n < 0x80) return n;
    var v = 0;
    for (var k = n & 0x7f; k > 0; k--) {
      v = (v << 8) | der[i++];
    }
    return v;
  }

  List<int> readInt() {
    if (der[i++] != 0x02) throw const FormatException('not an INTEGER');
    final len = readLen();
    var v = der.sublist(i, i + len);
    i += len;
    while (v.length > 32 && v.first == 0) {
      v = v.sublist(1);
    }
    if (v.length > 32) throw const FormatException('integer too long');
    return [...List.filled(32 - v.length, 0), ...v];
  }

  if (der[i++] != 0x30) throw const FormatException('not a SEQUENCE');
  readLen();
  return [...readInt(), ...readInt()];
}

/// RFC 7638 JWK thumbprint (base64url SHA-256), as Uapg.Mobile.Proof.thumbprint/1.
String jwkThumbprint(Map<String, String> jwk) {
  final members = jwk['kty'] == 'EC'
      ? '{"crv":"${jwk['crv']}","kty":"EC","x":"${jwk['x']}","y":"${jwk['y']}"}'
      : '{"crv":"${jwk['crv']}","kty":"OKP","x":"${jwk['x']}"}';
  return b64(Sha256().toSync().hashSync(utf8.encode(members)).bytes);
}

/// The pairing binding of the attestation challenge: hex SHA-256 of the
/// code, upper-cased, without dashes and spaces.
String codeBinding(String code) {
  final norm = code.toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
  return Sha256()
      .toSync()
      .hashSync(utf8.encode(norm))
      .bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
}

/// The 32-byte attestation challenge (spec §8.3), as
/// Uapg.Mobile.Attestation.challenge/3: SHA-256 of
/// `"uapg-attest-v1" 0 purpose 0 binding [0 thumbprint]`. Pass [jwk] for
/// App Attest and Play Integrity; leave it out for Android key attestation.
List<int> attestChallenge(String purpose, String binding,
        [Map<String, String>? jwk]) =>
    Sha256()
        .toSync()
        .hashSync(utf8.encode([
          'uapg-attest-v1',
          purpose,
          binding,
          if (jwk != null) jwkThumbprint(jwk)
        ].join('\u0000')))
        .bytes;

/// base64url SHA-256 of the canonical JSON of [args].
String argumentsHash(Map<String, Object?> args) =>
    b64(Sha256().toSync().hashSync(utf8.encode(canonicalJson(args))).bytes);
