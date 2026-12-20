// On-device check (Android emulator or a phone): pair with a running dev
// gateway, let it invoke createNote, allow it in the dialog, see the note,
// ask the gateway's agent (with UAPG_CHAT), rotate the device key, unpair. On Android the key is a Keystore key whose
// attestation the gateway records.
//
//   examples/mobile/device_e2e.sh   (starts the gateway and passes the code)
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:uapg_notes/main.dart';

const code = String.fromEnvironment('UAPG_CODE');
const endpoint = String.fromEnvironment(
  'UAPG_ENDPOINT',
  defaultValue: 'http://10.0.2.2:4041/uapg/mobile/rpc',
);

// Set when the gateway has an agent (device_e2e.sh starts a stand-in LLM).
const chat = bool.fromEnvironment('UAPG_CHAT');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('pairs, runs createNote after the user allows it', (
    tester,
  ) async {
    expect(code, isNotEmpty, reason: 'pass --dart-define=UAPG_CODE=...');
    await tester.pumpWidget(const NotesApp());
    await tester.enterText(
      find.widgetWithText(TextField, 'Gateway endpoint'),
      endpoint,
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Pairing code'),
      code,
    );
    await tester.tap(find.text('Pair'));

    // The gateway invokes createNote once the card is announced.
    for (var i = 0; i < 120 && find.text('Allow').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.textContaining('wants to create the note'), findsOneWidget);
    await tester.tap(find.text('Allow'));

    for (var i = 0; i < 40 && find.text('Notes (1)').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('Notes (1)'), findsOneWidget);
    // Give the bridge time to send the signed result.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.textContaining('paired dev_'), findsOneWidget);

    // Ask the gateway's agent; the reply streams into the log.
    if (chat) {
      for (
        var i = 0;
        i < 40 && find.widgetWithText(TextField, 'Message').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      await tester.enterText(find.widgetWithText(TextField, 'Message'), 'hi');
      await tester.tap(find.byIcon(Icons.send));
      // Put the keyboard away so the log stays on screen (small phones).
      FocusManager.instance.primaryFocus?.unfocus();
      for (
        var i = 0;
        i < 40 &&
            find
                .textContaining('hello phone', skipOffstage: false)
                .evaluate()
                .isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(
        find.textContaining('hello phone', skipOffstage: false),
        findsOneWidget,
      );
    }

    // Rotate the device key; later requests are signed with the new one.
    await tester.ensureVisible(find.text('Rotate key'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Rotate key'));
    for (
      var i = 0;
      i < 40 &&
          find
              .textContaining('rotated key', skipOffstage: false)
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(
      find.textContaining('rotated key', skipOffstage: false),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Unpair'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Unpair'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  });
}
