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

  /// The device key. Ed25519 here because the `cryptography` package has a
  /// pure-Dart implementation; a production app should prefer a P-256 key
  /// held by Android Keystore or the Secure Enclave (ES256), through a
  /// platform channel. The gateway accepts both.
  final SimpleKeyPair key;
  Pairing? pairing;
  int _id = 0;

  UapgBridge(this.endpoint, this.key, {http.Client? client, this.pairing})
      : _http = client ?? http.Client();

  static Future<SimpleKeyPair> newKey() => Ed25519().newKeyPair();

  Future<Map<String, String>> publicJwk() async {
    final pub = await key.extractPublicKey();
    return {'kty': 'OKP', 'crv': 'Ed25519', 'x': b64(pub.bytes)};
  }

  // --- methods (spec §6) -------------------------------------------------

  Future<Pairing> pair(String code,
      {String name = '', String platform = 'android'}) async {
    final r = await call(
        'mobile/pair',
        {
          'code': code,
          'device': {'name': name, 'platform': platform},
          'publicKey': await publicJwk(),
        },
        auth: false);
    final p = Pairing(r['deviceId'] as String, r['token'] as String);
    pairing = p;
    return p;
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
      Map<String, Object?> header, Map<String, Object?> claims) async {
    final h = {...header, 'alg': 'EdDSA'};
    final input =
        '${b64(utf8.encode(jsonEncode(h)))}.${b64(utf8.encode(jsonEncode(claims)))}';
    final sig = await Ed25519().sign(utf8.encode(input), keyPair: key);
    return '$input.${b64(sig.bytes)}';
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

/// base64url SHA-256 of the canonical JSON of [args].
String argumentsHash(Map<String, Object?> args) =>
    b64(Sha256().toSync().hashSync(utf8.encode(canonicalJson(args))).bytes);
