import 'package:flutter_test/flutter_test.dart';
import 'package:uapg_notes/main.dart';

void main() {
  testWidgets('starts unpaired with a pair button', (tester) async {
    await tester.pumpWidget(const NotesApp());
    expect(find.text('UAPG Notes'), findsOneWidget);
    expect(find.text('Pair'), findsOneWidget);
    expect(find.text('Notes (0)'), findsOneWidget);
  });
}
