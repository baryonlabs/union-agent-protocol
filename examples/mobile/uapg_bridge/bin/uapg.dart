// A command-line device for trying a UAPG gateway by hand
// (docs/hands-on/README.md). It keeps its pairing in a state file, so each
// command is one step of the protocol:
//
//   dart run bin/uapg.dart pair http://127.0.0.1:4040/uapg/mobile/rpc K7M2-QX9P
//   dart run bin/uapg.dart agents
//   dart run bin/uapg.dart ask llm-os "Hello"
//   dart run bin/uapg.dart stream llm-os "Hello"
//   dart run bin/uapg.dart announce --notes        # or a card file
//   dart run bin/uapg.dart serve                   # run one batch of invocations
//   dart run bin/uapg.dart rotate
//   dart run bin/uapg.dart status
//   dart run bin/uapg.dart bye
//
// Options: --state FILE (default .uapg-device.json), --yes (approve without
// asking), --name NAME, --app APP_REF.
//
// The state file holds the device token and the private key seed in clear:
// development only. It is written with mode 600.
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:uapg_bridge/notes_card.dart';
import 'package:uapg_bridge/uapg_bridge.dart';

const usage = '''
usage: dart run bin/uapg.dart [--state FILE] COMMAND ...
  pair ENDPOINT CODE [--name NAME] [--app APP_REF]
  status | agents | rotate | bye
  ask AGENT TEXT...  |  stream AGENT TEXT...
  announce (--notes | CARD.json ...)
  serve [--yes] [--wait SECONDS]''';

Future<void> main(List<String> argv) async {
  final args = [...argv];
  String? opt(String name) {
    final i = args.indexOf(name);
    if (i < 0 || i + 1 >= args.length) return null;
    final v = args[i + 1];
    args.removeRange(i, i + 2);
    return v;
  }

  bool flag(String name) => args.remove(name);

  final stateFile = File(opt('--state') ?? '.uapg-device.json');
  final yes = flag('--yes');
  final name = opt('--name') ?? 'uapg-cli';
  final app = opt('--app');
  final wait = int.tryParse(opt('--wait') ?? '') ?? 20;
  final notes = flag('--notes');
  if (args.isEmpty) fail(usage);

  try {
    final cmd = args.removeAt(0);
    if (cmd == 'pair') {
      if (args.length != 2) fail(usage);
      // A pairing code works once: make sure the state can be saved first.
      final existed = stateFile.existsSync();
      try {
        stateFile.openSync(mode: FileMode.append).closeSync();
        if (!existed) stateFile.deleteSync();
      } on FileSystemException catch (e) {
        fail(
            'cannot write ${stateFile.path}: ${e.osError?.message ?? e.message}');
      }
      final key = await SoftwareEd25519Key.generate();
      final b = UapgBridge(Uri.parse(args[0]), key);
      final p = await b.pair(args[1], name: name, platform: 'cli', app: app);
      await save(stateFile, b);
      print('paired: deviceId=${p.deviceId} '
          'key=${jwkThumbprint(await key.publicJwk())}'
          '${b.attestation == null ? '' : ' attestation=${b.attestation}'}');
      exit(0);
    }

    final b = await load(stateFile);
    switch (cmd) {
      case 'status':
        print('endpoint=${b.endpoint} deviceId=${b.pairing!.deviceId} '
            'key=${jwkThumbprint(await b.publicJwk())}');
      case 'agents':
        for (final a in await b.agents()) {
          print('${a['id']}\t${a['description']}');
        }
      case 'ask':
        if (args.length < 2) fail(usage);
        final sw = Stopwatch()..start();
        final reply = await b.ask(args[0], args.skip(1).join(' '));
        print(reply);
        stderr.writeln('(${sw.elapsedMilliseconds} ms)');
      case 'stream':
        if (args.length < 2) fail(usage);
        final sw = Stopwatch()..start();
        int? first;
        var pieces = 0;
        await b.askStreaming(args[0], args.skip(1).join(' '), onDelta: (d) {
          first ??= sw.elapsedMilliseconds;
          pieces++;
          stdout.write(d);
        });
        stdout.writeln();
        stderr.writeln('($pieces pieces, first after $first ms, '
            'done after ${sw.elapsedMilliseconds} ms)');
      case 'announce':
        final cards = notes
            ? [notesCard()]
            : [
                for (final f in args)
                  (jsonDecode(File(f).readAsStringSync()) as Map)
                      .cast<String, Object?>()
              ];
        if (cards.isEmpty) fail(usage);
        print(const JsonEncoder.withIndent('  ')
            .convert(await b.announce(cards)));
      case 'serve':
        final titles = <String>[];
        final done = await b.serveOnce({
          'createNote': (inv, confirm) async {
            if (!await confirm(
                'Create the note "${inv.arguments['title']}"?')) {
              return const Declined();
            }
            titles.add(inv.arguments['title'] as String);
            return Completed({'noteId': 'n${titles.length}'});
          },
          'listNotes': (inv, confirm) async => Completed({'titles': titles}),
        }, (prompt) async {
          if (yes) {
            print('$prompt -> yes (--yes)');
            return true;
          }
          stdout.write('$prompt [y/N] ');
          return (stdin.readLineSync() ?? '').trim().toLowerCase() == 'y';
        }, waitMs: wait * 1000);
        for (final inv in done) {
          print('ran ${inv.id} ${inv.function} ${inv.arguments}');
        }
        if (done.isEmpty) print('no invocations within $wait s');
      case 'rotate':
        final old = jwkThumbprint(await b.publicJwk());
        await b.rotateKey(await SoftwareEd25519Key.generate(), app: app);
        await save(stateFile, b);
        print('rotated: key $old -> ${jwkThumbprint(await b.publicJwk())}');
      case 'bye':
        await b.bye();
        stateFile.deleteSync();
        print('unpaired');
      default:
        fail(usage);
    }
  } on GatewayError catch (e) {
    fail('gateway error ${e.code}: ${e.message}'
        '${e.data == null ? '' : ' ${jsonEncode(e.data)}'}');
  } on StateError catch (e) {
    fail(e.message);
  } on SocketException catch (e) {
    fail('cannot reach the gateway: ${e.message}');
  }
  // Done: don't wait for idle keep-alive connections to time out (15 s).
  exit(0);
}

Never fail(String message) {
  stderr.writeln(message);
  exit(1);
}

Future<void> save(File f, UapgBridge b) async {
  final key = b.key as SoftwareEd25519Key;
  final seed = await key.keyPair.extractPrivateKeyBytes();
  f.writeAsStringSync(jsonEncode({
    'endpoint': b.endpoint.toString(),
    'deviceId': b.pairing!.deviceId,
    'token': b.pairing!.token,
    'seed': base64Url.encode(seed),
  }));
  if (!Platform.isWindows) Process.runSync('chmod', ['600', f.path]);
}

Future<UapgBridge> load(File f) async {
  if (!f.existsSync()) throw StateError('not paired (no ${f.path}); run pair');
  final s = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
  final pair =
      await Ed25519().newKeyPairFromSeed(base64Url.decode(s['seed'] as String));
  return UapgBridge(
      Uri.parse(s['endpoint'] as String), SoftwareEd25519Key(pair),
      pairing: Pairing(s['deviceId'] as String, s['token'] as String));
}
