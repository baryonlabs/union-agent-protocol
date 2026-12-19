// UAPG Notes: the smallest app that joins a UAPG gateway through the
// Mobile Extension (spec/mobile/README.md).
//
// It pairs with a pairing code, announces its Mobile App Card (createNote,
// listNotes), runs invocations from agents on the gateway (asking the user
// before createNote and signing the decision), and lets the user talk to a
// gateway agent such as llm-os, with the reply streaming in.
//
// On Android the device key is a Keystore P-256 key whose certificate chain
// attests the app (spec §8.3); on iOS the app sends App Attest evidence
// where available, and createNote is also an App Intent (Siri, Shortcuts).
//
// Notes and the pairing live in memory only; a real app would keep the
// token in secure storage and the key alias across launches.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:uapg_bridge/notes_card.dart';
import 'package:uapg_bridge/uapg_bridge.dart';

import 'platform.dart';

void main() => runApp(const NotesApp());

class NotesApp extends StatelessWidget {
  const NotesApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'UAPG Notes',
    theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
    home: const HomePage(),
  );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  // The Android emulator reaches the host machine at 10.0.2.2.
  final _url = TextEditingController(
    text:
        'http://${Platform.isAndroid ? '10.0.2.2' : '127.0.0.1'}:4040/uapg/mobile/rpc',
  );
  final _code = TextEditingController();
  final _chat = TextEditingController();

  final List<String> _notes = [];
  final List<String> _log = [];
  final List<Map<String, Object?>> _history = [];
  List<String> _agents = [];
  String? _agent;

  UapgBridge? _bridge;
  Completer<void>? _stop;
  bool _busy = false;

  String get _platform => Platform.isIOS ? 'ios' : 'android';

  void _say(String line) => setState(() => _log.insert(0, line));

  @override
  void initState() {
    super.initState();
    // Siri / Shortcuts run CreateNoteIntent; iOS has already asked the user.
    listenForIntents((title) async {
      setState(() => _notes.add(title));
      _say('created "$title" from an App Intent');
      return 'n${_notes.length}';
    });
  }

  // A device key for registering with [purpose]/[binding], and the attester
  // that goes with it: a Keystore key carries its own attestation; elsewhere
  // a software key, with App Attest evidence on iOS devices.
  Future<(DeviceKey, Attester)> _newKey(String purpose, String binding) async {
    final alias = 'uapg-${Random.secure().nextInt(1 << 32)}';
    final ks = await KeystoreKey.create(
      alias,
      attestChallenge(purpose, binding),
    );
    if (ks != null) return (ks as DeviceKey, (_, _, _) async => ks.evidence);
    return (
      await UapgBridge.newKey(),
      (String p, String b, Map<String, String> jwk) =>
          appAttest(attestChallenge(p, b, jwk)),
    );
  }

  // The functions this app's card declares. On Android, createNote would
  // call the app's own AppFunction; here the handler is the function.
  late final Map<String, FunctionHandler> _handlers = {
    'createNote': (inv, confirm) async {
      final title = inv.arguments['title'] as String;
      if (!await confirm('An agent wants to create the note "$title".')) {
        _say('declined createNote "$title"');
        return const Declined();
      }
      setState(() => _notes.add(title));
      _say('created "$title"');
      return Completed({'noteId': 'n${_notes.length}'});
    },
    'listNotes': (inv, confirm) async {
      _say('listed notes for an agent');
      return Completed({'titles': List.of(_notes)});
    },
  };

  Future<bool> _confirm(String prompt) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Allow?'),
          content: Text(prompt),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Decline'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Allow'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _pair() async {
    setState(() => _busy = true);
    try {
      final code = _code.text.trim();
      final (key, attester) = await _newKey('pair', codeBinding(code));
      final bridge = UapgBridge(Uri.parse(_url.text.trim()), key);
      final p = await bridge.pair(
        code,
        name: 'UAPG Notes',
        platform: _platform,
        app: notesAppRef(_platform),
        attester: attester,
      );
      _say(
        'paired ${p.deviceId} (${key.alg}); attestation: ${bridge.attestation}',
      );
      final a = await bridge.announce([notesCard(platform: _platform)]);
      _say('announce: $a');
      final agents = await bridge.agents();
      setState(() {
        _bridge = bridge;
        _agents = [for (final a in agents) a['id'] as String];
        _agent = _agents.isEmpty ? null : _agents.first;
      });
      _stop = Completer();
      unawaited(
        bridge.serve(_handlers, _confirm, stop: _stop!.future).catchError((
          Object e,
        ) {
          _say('serving stopped: $e');
        }),
      );
    } on Object catch (e) {
      _say('pairing failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _rotate() async {
    final bridge = _bridge;
    if (bridge == null) return;
    try {
      final (key, attester) = await _newKey('rotate', bridge.pairing!.deviceId);
      await bridge.rotateKey(
        key,
        app: notesAppRef(_platform),
        attester: attester,
      );
      _say('rotated key (${key.alg}); attestation: ${bridge.attestation}');
    } on Object catch (e) {
      _say('key rotation failed: $e');
    }
  }

  Future<void> _unpair() async {
    _stop?.complete();
    await _bridge?.bye();
    setState(() => _bridge = null);
    _say('unpaired');
  }

  Future<void> _send() async {
    final text = _chat.text.trim();
    if (text.isEmpty || _bridge == null || _agent == null) return;
    _chat.clear();
    _say('you → $_agent: $text');
    try {
      // The reply streams in: one log line, growing.
      _say('$_agent: …');
      var partial = '';
      final reply = await _bridge!.askStreaming(
        _agent!,
        text,
        contextId: 'notes-app',
        history: _history,
        onDelta: (d) => setState(() => _log[0] = '$_agent: ${partial += d}'),
      );
      _history
        ..add({
          'role': 'user',
          'parts': [
            {'text': text},
          ],
        })
        ..add({
          'role': 'agent',
          'parts': [
            {'text': reply},
          ],
        });
      setState(() => _log[0] = '$_agent: $reply');
    } on Object catch (e) {
      _say('agent error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final paired = _bridge != null;
    return Scaffold(
      appBar: AppBar(title: const Text('UAPG Notes')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _url,
            decoration: const InputDecoration(labelText: 'Gateway endpoint'),
            enabled: !paired,
          ),
          TextField(
            controller: _code,
            decoration: const InputDecoration(labelText: 'Pairing code'),
            enabled: !paired,
          ),
          const SizedBox(height: 8),
          paired
              ? Row(
                  children: [
                    OutlinedButton(
                      onPressed: _rotate,
                      child: const Text('Rotate key'),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _unpair,
                      child: const Text('Unpair'),
                    ),
                  ],
                )
              : FilledButton(
                  onPressed: _busy ? null : _pair,
                  child: const Text('Pair'),
                ),
          const Divider(height: 32),
          Text(
            'Notes (${_notes.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final n in _notes)
            ListTile(
              dense: true,
              leading: const Icon(Icons.note),
              title: Text(n),
            ),
          const Divider(height: 32),
          if (paired && _agents.isNotEmpty) ...[
            DropdownButton<String>(
              value: _agent,
              items: [
                for (final a in _agents)
                  DropdownMenuItem(value: a, child: Text(a)),
              ],
              onChanged: (v) => setState(() => _agent = v),
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _chat,
                    decoration: const InputDecoration(labelText: 'Message'),
                  ),
                ),
                IconButton(onPressed: _send, icon: const Icon(Icons.send)),
              ],
            ),
            const Divider(height: 32),
          ],
          Text('Log', style: Theme.of(context).textTheme.titleMedium),
          for (final l in _log.take(50))
            Text(
              l,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
        ],
      ),
    );
  }
}
