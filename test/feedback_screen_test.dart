import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nirang/features/feedback/feedback_screen.dart';

void main() {
  const control = MethodChannel('dev.nirang.client/control');

  testWidgets('a lost acknowledgement can be retried after reopening', (
    tester,
  ) async {
    final submissions = <Map<Object?, Object?>>[];
    final firstResponse = Completer<Map<String, Object?>>();
    var diagnoses = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(control, (call) async {
      switch (call.method) {
        case 'feedbackContext':
          final includeConfig =
              (call.arguments as Map)['includeConfig'] == true;
          return {
            'selected_server': {'name': 'Example'},
            if (includeConfig) 'selected_config': 'synthetic configuration',
          };
        case 'diagnoseConnection':
          return {
            'stale': false,
            'rows': [
              {'name': 'tcp', 'status': 'pass', 'ms': ++diagnoses},
            ],
          };
        case 'submitFeedback':
          final payload = Map<Object?, Object?>.from(call.arguments as Map);
          submissions.add(payload);
          if (submissions.length == 1) return firstResponse.future;
          if (submissions.length == 3) {
            throw PlatformException(code: 'feedback_failed');
          }
          return {'ok': true, 'report_id': payload['report_id']};
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(control, null));

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const FeedbackScreen(),
                  ),
                ),
                child: const Text('Open report'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> open() async {
      await tester.tap(find.text('Open report'));
      await tester.pumpAndSettle();
    }

    Future<void> revealSend() async {
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Send to administrator'));
      await tester.pumpAndSettle();
    }

    await open();
    await tester.enterText(find.byType(TextField), 'Retain my report');
    await revealSend();
    await tester.tap(find.text('Send to administrator'));
    await tester.tap(find.text('Send to administrator'));
    await tester.pump();
    expect(submissions, hasLength(1));
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(FeedbackScreen), findsOneWidget);
    expect(submissions, hasLength(1));

    firstResponse.completeError(PlatformException(code: 'feedback_failed'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await open();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Retain my report',
    );
    await revealSend();
    await tester.tap(find.text('Send to administrator'));
    await tester.pumpAndSettle();
    expect(submissions, hasLength(2));
    expect(submissions.last, submissions.first);
    expect(find.text('Sent'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await open();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );

    await tester.enterText(find.byType(TextField), 'Optional attachment');
    final configTitle = find.text('Attach selected configuration');
    await tester.ensureVisible(configTitle);
    await tester.tap(configTitle);
    await tester.pumpAndSettle();
    await revealSend();
    await tester.tap(find.text('Send to administrator'));
    await tester.pumpAndSettle();
    expect(submissions[2]['selected_config'], 'synthetic configuration');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await open();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'Optional attachment',
    );
    expect(find.text('Preview attached configuration'), findsNothing);
    await revealSend();
    await tester.tap(find.text('Send to administrator'));
    await tester.pumpAndSettle();
    expect(submissions, hasLength(4));
    expect(submissions.last.containsKey('selected_config'), isFalse);
  });
}
