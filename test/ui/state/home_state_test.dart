import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/data_source_mode.dart';
import 'package:lumen/models/hour_segment.dart';
import 'package:lumen/models/power_event.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/models/schedule_view_mode.dart';
import 'package:lumen/ui/state/home_state.dart';

void main() {
  group('HomeState.hasDisplayData Tests', () {
    final validSchedule = DailySchedule(List.filled(24, LightStatus.on));
    final emptySchedule = DailySchedule.empty();
    final sampleSegments = List.generate(
      24,
      (i) => [
        const HourSegment(0, 1, Colors.green,
            status: LightStatus.on, isFuture: false)
      ],
    );
    final sampleIntervals = [
      PowerOutageInterval(
        start: DateTime(2026, 10, 3, 10, 0),
        end: DateTime(2026, 10, 3, 12, 0),
      ),
    ];
    final sampleVersions = [
      ScheduleVersion(
        hash: '1' * 24,
        savedAt: DateTime(2026, 10, 3, 8, 0),
        outageMinutes: 0,
      ),
    ];

    group('Predicted Mode', () {
      test('returns true when currentDisplaySchedule is non-empty', () {
        final state = HomeState(
          dataSourceMode: DataSourceMode.predicted,
          currentDisplaySchedule: validSchedule,
        );
        expect(state.hasDisplayData, isTrue);
      });

      test('returns false when currentDisplaySchedule is null or empty', () {
        const stateNull = HomeState(
          dataSourceMode: DataSourceMode.predicted,
          currentDisplaySchedule: null,
        );
        expect(stateNull.hasDisplayData, isFalse);

        final stateEmpty = HomeState(
          dataSourceMode: DataSourceMode.predicted,
          currentDisplaySchedule: emptySchedule,
        );
        expect(stateEmpty.hasDisplayData, isFalse);
      });
    });

    group('Real Mode - Today', () {
      test('returns true when realHourSegments is available', () {
        final state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.today,
          realHourSegments: sampleSegments,
        );
        expect(state.hasDisplayData, isTrue);
      });

      test('returns false when realHourSegments is null', () {
        const state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.today,
          realHourSegments: null,
        );
        expect(state.hasDisplayData, isFalse);
      });
    });

    group('Real Mode - Tomorrow', () {
      test('returns true when realHourSegments and schedule are present', () {
        final state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.tomorrow,
          currentDisplaySchedule: validSchedule,
          realHourSegments: sampleSegments,
        );
        expect(state.hasDisplayData, isTrue);
      });

      test('returns false when schedule is missing or empty', () {
        final stateNull = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.tomorrow,
          currentDisplaySchedule: null,
          realHourSegments: sampleSegments,
        );
        expect(stateNull.hasDisplayData, isFalse);

        final stateEmpty = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.tomorrow,
          currentDisplaySchedule: emptySchedule,
          realHourSegments: sampleSegments,
        );
        expect(stateEmpty.hasDisplayData, isFalse);
      });
    });

    group('Real Mode - History / Past', () {
      test('returns true when realOutageIntervals has items', () {
        final state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.history,
          realHourSegments: sampleSegments,
          realOutageIntervals: sampleIntervals,
          historyVersions: const [],
        );
        expect(state.hasDisplayData, isTrue);
      });

      test(
          'returns false in real mode when intervals and coverage empty even if historyVersions has items',
          () {
        final state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.yesterday,
          realHourSegments: sampleSegments,
          realOutageIntervals: const [],
          historyVersions: sampleVersions,
          hasRealCoverage: false,
        );
        expect(state.hasDisplayData, isFalse);
      });

      test(
          'returns true when hasRealCoverage is true even if intervals and versions empty',
          () {
        final state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.yesterday,
          realHourSegments: sampleSegments,
          realOutageIntervals: const [],
          historyVersions: const [],
          hasRealCoverage: true,
        );
        expect(state.hasDisplayData, isTrue);
      });

      test(
          'returns false when both realOutageIntervals and historyVersions are empty and no coverage',
          () {
        final state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.history,
          realHourSegments: sampleSegments,
          realOutageIntervals: const [],
          historyVersions: const [],
          hasRealCoverage: false,
        );
        expect(state.hasDisplayData, isFalse);
      });
    });

    group('HomeState.isMissingRealDataSource Tests', () {
      test(
          'returns true when real mode today, no intervals, and source not configured',
          () {
        const state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.today,
          realOutageIntervals: [],
          isRealSourceConfigured: false,
        );
        expect(state.isMissingRealDataSource, isTrue);
      });

      test('returns false when isRealSourceConfigured is true', () {
        const state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.today,
          realOutageIntervals: [],
          isRealSourceConfigured: true,
        );
        expect(state.isMissingRealDataSource, isFalse);
      });

      test('returns false when realOutageIntervals is not empty', () {
        final state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.today,
          realOutageIntervals: sampleIntervals,
          isRealSourceConfigured: false,
        );
        expect(state.isMissingRealDataSource, isFalse);
      });

      test('returns false when viewMode is not today', () {
        const state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.real,
          viewMode: ScheduleViewMode.tomorrow,
          realOutageIntervals: [],
          isRealSourceConfigured: false,
        );
        expect(state.isMissingRealDataSource, isFalse);
      });

      test('returns false when not in real mode', () {
        const state = HomeState(
          powerMonitorEnabled: true,
          dataSourceMode: DataSourceMode.predicted,
          viewMode: ScheduleViewMode.today,
          realOutageIntervals: [],
          isRealSourceConfigured: false,
        );
        expect(state.isMissingRealDataSource, isFalse);
      });
    });

    group('isEmergencyActive', () {
      test('defaults to false', () {
        const state = HomeState();
        expect(state.isEmergencyActive, isFalse);
      });

      test('can be set and copied via copyWith', () {
        const state = HomeState();
        final emergencyState = state.copyWith(isEmergencyActive: true);
        expect(emergencyState.isEmergencyActive, isTrue);

        final restoredState = emergencyState.copyWith(isEmergencyActive: false);
        expect(restoredState.isEmergencyActive, isFalse);
      });
    });

    group('shouldShowHouseStatusCard', () {
      const address = SavedAddress(
        id: 'addr_kyiv',
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );

      test('defaults alwaysShowHouseStatusCard to false', () {
        const state = HomeState();
        expect(state.alwaysShowHouseStatusCard, isFalse);
      });

      test('shows add-address prompt when activeAddress is null and not hidden',
          () {
        const state = HomeState(viewMode: ScheduleViewMode.today);
        expect(state.shouldShowHouseStatusCard, isTrue);
      });

      test('hides card in history mode or when hideHouseStatusCard is true',
          () {
        const emergencyStatus = HouseOutageStatus(
          city: 'м. Київ',
          street: 'вул. Хрещатик',
          house: '10А',
          kind: HouseOutageKind.emergencyRepair,
        );
        const historyState = HomeState(
          viewMode: ScheduleViewMode.yesterday,
          activeAddress: address,
          addressStatuses: {'addr_kyiv': emergencyStatus},
          alwaysShowHouseStatusCard: true,
        );
        expect(historyState.shouldShowHouseStatusCard, isFalse);

        const hiddenState = HomeState(
          viewMode: ScheduleViewMode.today,
          activeAddress: address,
          addressStatuses: {'addr_kyiv': emergencyStatus},
          alwaysShowHouseStatusCard: true,
          hideHouseStatusCard: true,
        );
        expect(hiddenState.shouldShowHouseStatusCard, isFalse);
      });

      test('when alwaysShowHouseStatusCard is false, shows card only for alert-worthy outages',
          () {
        const noStatusState = HomeState(
          activeAddress: address,
          alwaysShowHouseStatusCard: false,
        );
        expect(noStatusState.shouldShowHouseStatusCard, isFalse);

        for (final kind in HouseOutageKind.values) {
          final status = HouseOutageStatus(
            city: 'м. Київ',
            street: 'вул. Хрещатик',
            house: '10А',
            kind: kind,
          );
          final state = HomeState(
            activeAddress: address,
            addressStatuses: {'addr_kyiv': status},
            alwaysShowHouseStatusCard: false,
          );
          expect(
            state.shouldShowHouseStatusCard,
            kind.isAlertWorthy,
            reason: 'Expected ${kind.name} visibility to match isAlertWorthy',
          );
        }
      });

      test('when alwaysShowHouseStatusCard is true, shows card for any non-hidden status',
          () {
        const noStatusState = HomeState(
          activeAddress: address,
          alwaysShowHouseStatusCard: true,
        );
        expect(noStatusState.shouldShowHouseStatusCard, isTrue);

        for (final kind in HouseOutageKind.values) {
          final status = HouseOutageStatus(
            city: 'м. Київ',
            street: 'вул. Хрещатик',
            house: '10А',
            kind: kind,
          );
          final state = HomeState(
            activeAddress: address,
            addressStatuses: {'addr_kyiv': status},
            alwaysShowHouseStatusCard: true,
          );
          expect(state.shouldShowHouseStatusCard, isTrue);
        }
      });
    });

    group('shouldShowEmergencyAlertBanner', () {
      test('shows banner only when emergency is active and not hidden', () {
        for (final isActive in [false, true]) {
          for (final isHidden in [false, true]) {
            final state = HomeState(
              isEmergencyActive: isActive,
              hideEmergencyAlertBanner: isHidden,
            );
            expect(
              state.shouldShowEmergencyAlertBanner,
              isActive && !isHidden,
              reason:
                  'Expected active=$isActive, hidden=$isHidden -> ${isActive && !isHidden}',
            );
          }
        }
      });

      test('copyWith updates hideEmergencyAlertBanner independently', () {
        const initial = HomeState(isEmergencyActive: true);
        expect(initial.hideEmergencyAlertBanner, isFalse);
        expect(initial.shouldShowEmergencyAlertBanner, isTrue);

        final hidden = initial.copyWith(hideEmergencyAlertBanner: true);
        expect(hidden.isEmergencyActive, isTrue);
        expect(hidden.hideEmergencyAlertBanner, isTrue);
        expect(hidden.shouldShowEmergencyAlertBanner, isFalse);

        final restored = hidden.copyWith(hideEmergencyAlertBanner: false);
        expect(restored.isEmergencyActive, isTrue);
        expect(restored.hideEmergencyAlertBanner, isFalse);
        expect(restored.shouldShowEmergencyAlertBanner, isTrue);
      });
    });
  });
}
