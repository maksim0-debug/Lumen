import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/kyiv_oblast_raion.dart';
import 'package:lumen/ui/state/home_state.dart';
import 'package:lumen/ui/widgets/home/emergency_alert_banner.dart';

SavedAddress _saved(String id, String city, {KyivOblastRaion? raionOverride}) =>
    SavedAddress(
      id: id,
      region: DtekRegion.krem,
      city: city,
      street: 'вул. Шевченка',
      house: '10',
      groups: const ['GPV2.1'],
      preferredGroup: 'GPV2.1',
      raionOverride: raionOverride,
    );

void main() {
  const bilaTserkvaNotice =
      'Шановні клієнти!\n\n'
      'За наказом НЕК Укренерго 23.12 діють стабілізаційні відключення електроенергії.\n\n'
      'Через аварію в мережі знеструмлено частково м. Біла Церква та Білоцерківський район. Тут графіки не діють.';

  testWidgets(
      'HomeState + EmergencyAlertBanner shows district copy for Fursy, opens dialog with context pill, and hides completely when switched to Bucha',
      (tester) async {
    final fursyState = HomeState(
      currentRegion: DtekRegion.krem,
      isEmergencyActive: true,
      isEmergencyPossible: true,
      emergencyNoticeText: bilaTserkvaNotice,
      emergencyScope: EmergencyScope.raions,
      emergencyAffectedRaions: const {KyivOblastRaion.bilaTserkva},
      activeAddress: _saved('home', 'с. Фурси'),
    );

    expect(fursyState.shouldShowEmergencyAlertBanner, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmergencyAlertBanner(
            isActive: fursyState.shouldShowEmergencyAlertBanner,
            isStale: fursyState.isEmergencyStatusStale,
            isPossible: fursyState.isEmergencyPossible,
            noticeText: fursyState.emergencyNoticeText,
            presentation: fursyState.emergencyBannerPresentation,
            region: DtekRegion.krem,
          ),
        ),
      ),
    );

    expect(find.text('Екстрені відключення у вашому районі'), findsOneWidget);
    expect(
      find.text('Частково у Білоцерківському р-ні · графіки не діють'),
      findsOneWidget,
    );

    // Tap banner -> opens dialog with location context pill + verbatim DTEK text.
    await tester.tap(find.byType(EmergencyAlertBanner));
    await tester.pumpAndSettle();
    expect(find.text('Повідомлення ДТЕК (Київська обл.)'), findsOneWidget);
    expect(find.text('Білоцерківський район (с. Фурси)'), findsOneWidget);
    expect(find.text(bilaTserkvaNotice), findsOneWidget);
    await tester.tap(find.text('Закрити'));
    await tester.pumpAndSettle();

    // Switch activeAddress to Bucha -> banner is completely suppressed.
    final buchaState = fursyState.copyWith(
      activeAddress: _saved('work', 'м. Буча'),
    );
    expect(buchaState.shouldShowEmergencyAlertBanner, isFalse);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmergencyAlertBanner(
            isActive: buchaState.shouldShowEmergencyAlertBanner,
            isStale: buchaState.isEmergencyStatusStale,
            isPossible: buchaState.isEmergencyPossible,
            noticeText: buchaState.emergencyNoticeText,
            presentation: buchaState.emergencyBannerPresentation,
            region: DtekRegion.krem,
          ),
        ),
      ),
    );

    expect(find.text('Екстрені відключення у вашому районі'), findsNothing);
    expect(find.text('Можливі екстрені відключення'), findsNothing);

    // Clear activeAddress (queue-only mode) -> fail-open fallback with affected raion hint.
    final queueOnlyState = buchaState.copyWith(clearActiveAddress: true);
    expect(queueOnlyState.shouldShowEmergencyAlertBanner, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmergencyAlertBanner(
            isActive: queueOnlyState.shouldShowEmergencyAlertBanner,
            isStale: queueOnlyState.isEmergencyStatusStale,
            isPossible: queueOnlyState.isEmergencyPossible,
            noticeText: queueOnlyState.emergencyNoticeText,
            presentation: queueOnlyState.emergencyBannerPresentation,
            region: DtekRegion.krem,
          ),
        ),
      ),
    );

    expect(find.text('Можливі екстрені відключення'), findsOneWidget);
    expect(
      find.text('Білоцерківський р-н · можливі відхилення'),
      findsOneWidget,
    );
  });
}
