// Command-line end-to-end check against a running gateway
// (examples/mobile/dev_gateway.exs --e2e CODE_FILE).
//
//   dart run bin/e2e.dart http://127.0.0.1:4040/uapg/mobile/rpc /tmp/code [--ask llm-os]
import 'dart:io';

import 'package:uapg_bridge/notes_card.dart';
import 'package:uapg_bridge/uapg_bridge.dart';

Future<void> main(List<String> args) async {
  final endpoint = Uri.parse(args[0]);
  final codeFile = File(args[1]);
  final askAgent =
      args.contains('--ask') ? args[args.indexOf('--ask') + 1] : null;

  for (var i = 0; i < 50 && !codeFile.existsSync(); i++) {
    await Future.delayed(const Duration(milliseconds: 200));
  }
  final code = codeFile.readAsStringSync().trim();

  final bridge = UapgBridge(endpoint, await UapgBridge.newKey());
  final p = await bridge.pair(code, name: 'dart-e2e', platform: 'android');
  print('paired ${p.deviceId}');

  final a = await bridge.announce([notesCard()]);
  print('announce $a');

  final notes = <String>[];
  final invs = await bridge.serveOnce({
    'createNote': (inv, confirm) async {
      if (!await confirm('Create "${inv.arguments['title']}"?'))
        return const Declined();
      notes.add(inv.arguments['title'] as String);
      return Completed({'noteId': 'n${notes.length}'});
    },
    'listNotes': (inv, confirm) async => Completed({'titles': notes}),
  }, (prompt) async {
    print('confirm: $prompt -> yes');
    return true;
  }, waitMs: 20000);
  print('served ${invs.map((i) => i.function).toList()}');

  // Rotate to a new key; the next requests are signed with it.
  await bridge.rotateKey(await UapgBridge.newKey());
  print('rotated key; poll -> ${(await bridge.poll(waitMs: 0)).length}');

  if (askAgent != null) {
    print(
        'agent says: ${await bridge.ask(askAgent, 'Say hello to the phone.')}');
    final deltas = <String>[];
    final whole = await bridge.askStreaming(askAgent, 'Stream a greeting.',
        onDelta: deltas.add);
    print('agent streamed ${deltas.length} pieces: $whole');
  }
  await bridge.bye();
  exit(invs.isEmpty ? 1 : 0);
}
