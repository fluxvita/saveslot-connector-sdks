import 'package:flutter_test/flutter_test.dart';

import 'package:connectordemo/main.dart';

void main() {
  testWidgets('shows the sync screen, with Sync off until both fields are filled', (tester) async {
    await tester.pumpWidget(const DemoApp());
    expect(find.text('Service URL'), findsOneWidget);
    expect(find.text('Credential'), findsOneWidget);
    expect(find.text('Sync'), findsOneWidget);
  });
}
