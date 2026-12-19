import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/ui/dtek_verification_screen.dart';
import 'package:lumen/ui/widgets/home/dtek_verification_banner.dart';

void main() {
  test('isBenignVerificationNavigationError ignores Imperva redirect aborts',
      () {
    expect(
        isBenignVerificationNavigationError(WebResourceErrorType.CANCELLED),
        isTrue);
    expect(
        isBenignVerificationNavigationError(
            WebResourceErrorType.CONNECTION_ABORTED),
        isTrue);
    expect(
        isBenignVerificationNavigationError(WebResourceErrorType.UNKNOWN),
        isTrue);
    expect(
        isBenignVerificationNavigationError(WebResourceErrorType.HOST_LOOKUP),
        isFalse);
    expect(
        isBenignVerificationNavigationError(WebResourceErrorType.TIMEOUT),
        isFalse);
  });

  testWidgets(
      'DtekVerificationBanner renders without overflow on narrow mobile and triggers callback',
      (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: DtekVerificationBanner(onVerify: () => tapped++),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('dtek_verification_banner')), findsOneWidget);
    expect(find.text('Потрібна перевірка безпеки ДТЕК'), findsOneWidget);
    expect(find.byKey(const ValueKey('dtek_verify_button')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('dtek_verify_button')));
    await tester.pump();
    expect(tapped, 1);
  });

  testWidgets(
      'DtekVerificationBanner uses wide layout on desktop and respects isBusy',
      (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SizedBox(
            width: 800,
            child: DtekVerificationBanner(
              isBusy: true,
              onVerify: () => tapped++,
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('dtek_verification_banner')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('dtek_verify_button')));
    await tester.pump();
    expect(tapped, 0);
  });
}
