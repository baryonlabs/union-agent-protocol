import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:uapg_bridge/uapg_bridge.dart';

void main() {
  group('matches the gateway (Uapg.Mobile.Proof)', () {
    // Golden values computed with the Elixir gateway:
    //   Uapg.Mobile.Proof.arguments_hash/1, canonical/1, digest/1
    final args = {
      'title': '우유 사기',
      'n': 3,
      'x': 1.5,
      'nested': {
        'b': [true, null],
        'a': 'q"uote'
      },
    };

    test('canonical JSON', () {
      expect(canonicalJson(args),
          '{"n":3,"nested":{"a":"q\\"uote","b":[true,null]},"title":"우유 사기","x":1.5}');
    });

    test('argumentsHash', () {
      expect(
          argumentsHash(args), 'kqlIB00LIpnoI0EZFUH0fMRtLKJPHrboI475-cQ_WtE');
    });

    test('JWK thumbprints and the attestation challenge', () {
      const ec = {
        'kty': 'EC',
        'crv': 'P-256',
        'x': 'f83OJ3D2xF1Bg8vub9tLe1gHMzV76e8Tus9uPHvRVEU',
        'y': 'x_FEzRu9m36HLN_tue659LNpXW6pCyStikYjKIWI5a0'
      };
      const okp = {
        'kty': 'OKP',
        'crv': 'Ed25519',
        'x': '11qYAYKxCrfVS_7TyWQHOg7hcvPapiMlrwIaaPcHURo'
      };
      expect(jwkThumbprint(ec), 'oKIywvGUpTVTyxMQ3bwIIeQUudfr_CkLMjCE19ECD-U');
      // RFC 8037 appendix A.3.
      expect(jwkThumbprint(okp), 'kPrK_qmxVWaYVA9wwBF6Iuo3vVzz7TxHCTwXBygrS4k');
      expect(codeBinding('k7m2-qx9p'),
          'aca467967182579cd17036951428176d16d1fe096aa8debf3524dee706b30830');
      expect(b64(attestChallenge('pair', codeBinding('K7M2-QX9P'), ec)),
          'kz7GgqKJwyhWzQCmm3da6aWET32D2RiGE7vnNW7gjTg');
      expect(b64(attestChallenge('rotate', 'dev_abc', okp)),
          '3zZmYdLNp00qx_b0LJRz5iHNBufuj2YrL8qqI2ztAVM');
      expect(b64(attestChallenge('pair', codeBinding('K7M2-QX9P'))),
          '12Ip2ZZgmTnBV2qVR58_JbqXZJc4FefyopX9pVqNQOU');
    });

    test('digest', () async {
      expect(await digest(utf8.encode('tok')),
          'GnZ0607njffhrEOak8P6jjyUV4TU3sn9jjARc4svHWI');
    });
  });

  test('requests carry a verifiable proof bound to body and token', () async {
    final key = await UapgBridge.newKey();
    late http.Request seen;
    final client = MockClient((req) async {
      seen = req;
      return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'result': {'invocations': []}
          }),
          200);
    });
    final bridge = UapgBridge(
        Uri.parse('https://gw.example/uapg/mobile/rpc'), key,
        client: client, pairing: Pairing('dev_1', 'tok'));

    expect(await bridge.poll(waitMs: 0), isEmpty);
    expect(seen.headers['authorization'], 'Bearer tok');

    final parts = seen.headers['dpop']!.split('.');
    String dec(String s) =>
        utf8.decode(base64Url.decode(base64Url.normalize(s)));
    final header = jsonDecode(dec(parts[0])) as Map;
    final claims = jsonDecode(dec(parts[1])) as Map;
    expect(header['typ'], 'dpop+jwt');
    expect(header['alg'], 'EdDSA');
    expect(claims['htu'], 'https://gw.example/uapg/mobile/rpc');
    expect(claims['htm'], 'POST');
    expect(claims['ath'], await digest(utf8.encode('tok')));
    expect(claims['bh'], await digest(utf8.encode(seen.body)));

    final pub = await (key as SoftwareEd25519Key).keyPair.extractPublicKey();
    final ok = await Ed25519().verify(utf8.encode('${parts[0]}.${parts[1]}'),
        signature: Signature(base64Url.decode(base64Url.normalize(parts[2])),
            publicKey: pub));
    expect(ok, isTrue);
  });

  test('serveOnce runs handlers, signs the user decision, reports outcomes',
      () async {
    final key = await UapgBridge.newKey();
    final updates = <Map>[];
    final deadline = DateTime.now()
        .toUtc()
        .add(const Duration(minutes: 1))
        .toIso8601String();
    final inv = {
      'invocationId': 'inv_1',
      'appRef': 'android:dev.baryonlabs.uapg_notes',
      'function': 'createNote',
      'arguments': {'title': 'milk'},
      'argumentsHash': argumentsHash({'title': 'milk'}),
      'deadline': deadline,
      'confirmation': 'device',
    };
    final client = MockClient((req) async {
      final body = jsonDecode(req.body) as Map;
      final result = switch (body['method']) {
        'mobile/poll' => {
            'invocations': [
              inv,
              {...inv, 'invocationId': 'inv_2', 'function': 'missing'}
            ]
          },
        'mobile/update' => () {
            updates.add(body['params'] as Map);
            return {'state': 'completed'};
          }(),
        _ => {},
      };
      return http.Response(
          jsonEncode({'jsonrpc': '2.0', 'id': body['id'], 'result': result}),
          200);
    });
    final bridge = UapgBridge(Uri.parse('http://gw/rpc'), key,
        client: client, pairing: Pairing('d', 't'));

    await bridge.serveOnce({
      'createNote': (inv, confirm) async =>
          await confirm('Create "${inv.arguments['title']}"?')
              ? const Completed({'noteId': 'n1'})
              : const Declined(),
    }, (_) async => true, waitMs: 0);

    expect(updates[0]['status'], 'completed');
    expect(updates[0]['result'], {'noteId': 'n1'});
    final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url
        .normalize((updates[0]['receipt'] as String).split('.')[1])))) as Map;
    expect(claims['decision'], 'approved');
    expect(claims['invocationId'], 'inv_1');
    expect(updates[1]['status'], 'failed');
    expect((updates[1]['error'] as Map)['code'], 'not_found');
  });

  test('refuses to sign a receipt for arguments the user was not shown',
      () async {
    final bridge =
        UapgBridge(Uri.parse('http://gw/rpc'), await UapgBridge.newKey());
    final inv = Invocation.fromJson({
      'invocationId': 'i',
      'appRef': 'a',
      'function': 'f',
      'arguments': {'title': 'milk'},
      'argumentsHash': 'something-else',
      'deadline': DateTime.now().toUtc().toIso8601String(),
    });
    expect(() => bridge.signReceipt(inv, 'approved'), throwsStateError);
  });

  test('gateway errors surface as GatewayError', () async {
    final client = MockClient((_) async => http.Response(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'error': {'code': -32002, 'message': 'bad code'}
        }),
        200));
    final bridge = UapgBridge(
        Uri.parse('http://gw/rpc'), await UapgBridge.newKey(),
        client: client);
    expect(bridge.pair('XXXX-XXXX'),
        throwsA(isA<GatewayError>().having((e) => e.code, 'code', -32002)));
  });

  test('pair sends app and attestation for the pairing challenge', () async {
    final key = await UapgBridge.newKey();
    late Map sent;
    final client = MockClient((req) async {
      sent = jsonDecode(req.body) as Map;
      return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'result': {
              'deviceId': 'dev_1',
              'token': 't',
              'keyBound': true,
              'attestation': {'status': 'verified'}
            }
          }),
          200);
    });
    final bridge = UapgBridge(Uri.parse('https://gw/uapg/mobile/rpc'), key,
        client: client);
    List<Object>? asked;
    await bridge.pair('K7M2-QX9P', app: 'android:x.y',
        attester: (purpose, binding, jwk) async {
      asked = [purpose, binding, jwk];
      return {'format': 'android-key', 'chain': []};
    });
    final params = sent['params'] as Map;
    expect(params['app'], 'android:x.y');
    expect(params['attestation'], {'format': 'android-key', 'chain': []});
    expect(asked, ['pair', codeBinding('K7M2-QX9P'), await key.publicJwk()]);
    expect(bridge.attestation, {'status': 'verified'});
  });

  test('rotateKey signs with the old key, proves the new one, then switches',
      () async {
    final oldKey = await UapgBridge.newKey();
    final newKey = await UapgBridge.newKey();
    late http.Request seen;
    final client = MockClient((req) async {
      seen = req;
      return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'result': {'token': 't2', 'keyBound': true}
          }),
          200);
    });
    final bridge = UapgBridge(Uri.parse('https://gw/uapg/mobile/rpc'), oldKey,
        client: client, pairing: Pairing('dev_1', 't1'));
    await bridge.rotateKey(newKey);

    Map dec(String s) =>
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(s))))
            as Map;
    final params = (jsonDecode(seen.body) as Map)['params'] as Map;
    final proof = (params['keyProof'] as String).split('.');
    expect(dec(proof[0])['typ'], 'uapg-key-rotate+jwt');
    expect(dec(proof[0])['jwk'], await newKey.publicJwk());
    expect(dec(proof[1])['deviceId'], 'dev_1');
    expect(dec(proof[1])['jkt'], jwkThumbprint(await oldKey.publicJwk()));
    // The request itself was signed by the old key.
    expect(dec(seen.headers['dpop']!.split('.')[0])['jwk'],
        await oldKey.publicJwk());
    expect(bridge.pairing!.token, 't2');
    expect(identical(bridge.key, newKey), isTrue);
  });

  test('askStreaming passes deltas on and returns the whole reply', () async {
    final key = await UapgBridge.newKey();
    String ev(Map m) => 'data: ${jsonEncode(m)}\n\n';
    final client = MockClient.streaming((req, body) async {
      expect(req.headers['accept'], contains('text/event-stream'));
      final events = [
        ev({
          'jsonrpc': '2.0',
          'method': 'mobile/agent.delta',
          'params': {'text': 'Hel'}
        }),
        ev({
          'jsonrpc': '2.0',
          'method': 'mobile/agent.delta',
          'params': {'text': 'lo'}
        }),
        ev({
          'jsonrpc': '2.0',
          'id': 1,
          'result': {
            'message': {
              'role': 'agent',
              'parts': [
                {'text': 'Hello'}
              ]
            }
          }
        }),
      ];
      return http.StreamedResponse(
          Stream.fromIterable(events.map(utf8.encode)), 200,
          headers: {'content-type': 'text/event-stream'});
    });
    final bridge = UapgBridge(Uri.parse('https://gw/uapg/mobile/rpc'), key,
        client: client, pairing: Pairing('dev_1', 't'));
    final deltas = <String>[];
    expect(await bridge.askStreaming('llm-os', 'hi', onDelta: deltas.add),
        'Hello');
    expect(deltas, ['Hel', 'lo']);
  });

  test('ecdsaDerToRaw pads and strips to 32-byte r and s', () {
    final r = List<int>.generate(32, (i) => 0x80 + i % 16); // high bit set
    final sv = List<int>.generate(31, (i) => i + 1); // short
    final der = [
      0x30, 4 + 33 + 31, //
      0x02, 33, 0, ...r, //
      0x02, 31, ...sv,
    ];
    expect(ecdsaDerToRaw(der), [...r, 0, ...sv]);
    expect(() => ecdsaDerToRaw([0x31, 0]), throwsFormatException);
  });
}
