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

    final pub = await key.extractPublicKey();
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
}
