import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/main.dart';

void main() {
  testWidgets('KaraokeApp smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const KaraokeApp());
  });
}
