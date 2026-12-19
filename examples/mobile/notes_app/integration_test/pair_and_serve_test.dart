// On-device check (Android emulator or a phone): pair with a running dev
// gateway, let it invoke createNote, allow it in the dialog, see the note,
// rotate the device key, unpair. On Android the key is a Keystore key whose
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

    // Rotate the device key; later requests are signed with the new one.
    await tester.tap(find.text('Rotate key'));
    for (
      var i = 0;
      i < 40 && find.textContaining('rotated key').evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.textContaining('rotated key'), findsOneWidget);
    await tester.tap(find.text('Unpair'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  });
}
