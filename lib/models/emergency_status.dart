import 'dtek_region.dart';
import 'kyiv_oblast_raion.dart';

bool _sameRaionSet(Set<KyivOblastRaion> a, Set<KyivOblastRaion> b) =>
    a.length == b.length && a.containsAll(b);

/// A timestamped observation of the current DTEK emergency notice.
class EmergencyObservation {
  final DtekRegion region;
  final bool active;
  final int observedAt;
  final bool confirmed;
  final bool isPossible;
  final String noticeText;
  final EmergencyScope? scope;
  final Set<KyivOblastRaion> affectedRaions;

  const EmergencyObservation(
    this.active,
    this.observedAt, {
    this.region = DtekRegion.krem,
    this.confirmed = false,
    this.isPossible = false,
    this.noticeText = '',
    this.scope,
    this.affectedRaions = const <KyivOblastRaion>{},
  });

  static const maxAge = Duration(minutes: 15);

  bool isValidAt(int now) =>
      observedAt > 0 &&
      observedAt <= now + const Duration(minutes: 1).inMilliseconds &&
      now - observedAt <= maxAge.inMilliseconds;

  Map<String, Object> toTransport() => {
        'schemaVersion': 1,
        if (region != DtekRegion.krem) 'region': region.id,
        'active': active,
        'observedAt': observedAt,
        'confirmed': confirmed,
        'isPossible': isPossible,
        'noticeText': noticeText,
        if (active && scope != null) 'scope': scope!.id,
        if (active && affectedRaions.isNotEmpty)
          'affectedRaions': KyivOblastRaion.values
              .where(affectedRaions.contains)
              .map((r) => r.id)
              .toList(growable: false),
      };
}

/// Unknown and stale observations must never be presented as a cancellation.
class EmergencyStatus {
  final DtekRegion region;
  final bool? active;
  final int observedAt;
  final int changedAt;
  final int seenAt;
  final int? cancellationSince;
  final bool isPossible;
  final String noticeText;
  final EmergencyScope? scope;
  final Set<KyivOblastRaion> affectedRaions;

  const EmergencyStatus({
    this.region = DtekRegion.krem,
    this.active,
    this.observedAt = 0,
    this.changedAt = 0,
    this.seenAt = 0,
    this.cancellationSince,
    this.isPossible = false,
    this.noticeText = '',
    this.scope,
    this.affectedRaions = const <KyivOblastRaion>{},
  });

  static const freshness = Duration(minutes: 30);
  static const cancellationDelay = Duration(seconds: 30);
  static const confirmationWindow = Duration(minutes: 20);

  bool isFreshAt(int now) =>
      active != null &&
      observedAt > 0 &&
      observedAt <= now + const Duration(minutes: 1).inMilliseconds &&
      now - observedAt <= freshness.inMilliseconds;

  EmergencyStatus accept(EmergencyObservation observation, int now) {
    final confirmsPendingCancellation = observation.confirmed &&
        cancellationSince != null &&
        active == true &&
        !observation.active;
    if (!observation.isValidAt(now) ||
        observation.observedAt < seenAt ||
        (observation.observedAt == seenAt && !confirmsPendingCancellation)) {
      return this;
    }
    final time = observation.observedAt;
    // Legacy observations without verified page metadata still need a second
    // capture. Fresh parsed pages and confirmed pushes apply immediately.
    if (active == true && !observation.active && !observation.confirmed) {
      final first = cancellationSince;
      if (first == null || time - first > confirmationWindow.inMilliseconds) {
        return EmergencyStatus(
          region: region,
          active: active,
          observedAt: observedAt,
          changedAt: changedAt,
          seenAt: time,
          isPossible: isPossible,
          noticeText: noticeText,
          scope: scope,
          affectedRaions: affectedRaions,
          cancellationSince: time,
        );
      }
      if (time - first < cancellationDelay.inMilliseconds) {
        return EmergencyStatus(
          region: region,
          active: active,
          observedAt: observedAt,
          changedAt: changedAt,
          seenAt: time,
          isPossible: isPossible,
          noticeText: noticeText,
          scope: scope,
          affectedRaions: affectedRaions,
          cancellationSince: first,
        );
      }
    }
    final nextScope = observation.active ? observation.scope : null;
    final nextRaions = observation.active
        ? KyivOblastRaion.parseSet(observation.affectedRaions)
        : const <KyivOblastRaion>{};
    final unchanged = active == observation.active &&
        isPossible == observation.isPossible &&
        (!observation.active ||
            (scope == nextScope && _sameRaionSet(affectedRaions, nextRaions)));
    return EmergencyStatus(
      region: observation.region,
      active: observation.active,
      observedAt: time,
      seenAt: time,
      isPossible: observation.isPossible,
      noticeText: observation.noticeText,
      scope: nextScope,
      affectedRaions: nextRaions,
      changedAt: unchanged ? changedAt : time,
    );
  }

  Map<String, Object?> toJson() => {
        if (region != DtekRegion.krem) 'region': region.id,
        'active': active,
        'observedAt': observedAt,
        'changedAt': changedAt,
        'seenAt': seenAt,
        'cancellationSince': cancellationSince,
        'isPossible': isPossible,
        'noticeText': noticeText,
        if (active == true && scope != null) 'scope': scope!.id,
        if (active == true && affectedRaions.isNotEmpty)
          'affectedRaions': KyivOblastRaion.values
              .where(affectedRaions.contains)
              .map((r) => r.id)
              .toList(growable: false),
      };

  factory EmergencyStatus.fromJson(Map<String, dynamic> data) {
    if ((data['isPossible'] != null && data['isPossible'] is! bool) ||
        (data['noticeText'] != null && data['noticeText'] is! String) ||
        data['active'] is! bool ||
        !['observedAt', 'changedAt', 'seenAt']
            .every((key) => data[key] is int && (data[key] as int) > 0) ||
        (data['cancellationSince'] != null &&
            data['cancellationSince'] is! int) ||
        data['changedAt'] > data['observedAt'] ||
        data['observedAt'] > data['seenAt'] ||
        (data['cancellationSince'] != null &&
            (data['active'] != true ||
                data['cancellationSince'] < data['observedAt'] ||
                data['cancellationSince'] > data['seenAt']))) {
      throw const FormatException('Invalid emergency status');
    }
    final active = data['active'] as bool;
    final rawScope = data['scope'];
    final scope =
        active && rawScope is String ? EmergencyScope.tryParse(rawScope) : null;
    final affectedRaions = active
        ? KyivOblastRaion.parseSet(data['affectedRaions'])
        : const <KyivOblastRaion>{};
    return EmergencyStatus(
      region: DtekRegion.fromId(data['region'] as String?),
      active: active,
      observedAt: data['observedAt'] as int,
      changedAt: data['changedAt'] as int,
      seenAt: data['seenAt'] as int,
      cancellationSince: data['cancellationSince'] as int?,
      isPossible: data['isPossible'] as bool? ?? false,
      noticeText: data['noticeText'] as String? ?? '',
      scope: scope,
      affectedRaions: affectedRaions,
    );
  }
}

class EmergencyPush {
  final EmergencyObservation observation;
  final int expiresAt;
  DtekRegion get region => observation.region;
  const EmergencyPush(this.observation, this.expiresAt);

  static bool isEmergency(Map<String, dynamic> data) =>
      data['group'] == 'EMERGENCY' ||
      ['emergency_alert', 'emergency_started', 'emergency_cancelled']
          .contains(data['type']);

  static EmergencyPush? parse(Map<String, dynamic> data, int now) {
    final value = data['isEmergency'];
    final bool? active = switch (value) {
      true || 'true' => true,
      false || 'false' => false,
      _ => null,
    };
    if (!isEmergency(data) || active == null) {
      return null;
    }
    final observedAt = int.tryParse('${data['observedAt']}');
    final expiresAt = int.tryParse('${data['expiresAt']}');
    if (observedAt == null ||
        expiresAt == null ||
        expiresAt <= now ||
        expiresAt <= observedAt ||
        expiresAt - observedAt > EmergencyObservation.maxAge.inMilliseconds) {
      return null;
    }
    final possible = data['isPossible'];
    if (possible != null &&
        ![true, false, 'true', 'false'].contains(possible)) {
      return null;
    }
    if (data['noticeText'] != null && data['noticeText'] is! String) {
      return null;
    }
    final rawRegion = data['region'];
    if (rawRegion != null &&
        (rawRegion is! String || DtekRegion.tryParse(rawRegion) == null)) {
      return null;
    }
    final region = DtekRegion.fromId(rawRegion as String?);
    final rawScope = data['scope'];
    final scope =
        active && rawScope is String ? EmergencyScope.tryParse(rawScope) : null;
    final affectedRaions = active
        ? KyivOblastRaion.parseSet(data['affectedRaions'])
        : const <KyivOblastRaion>{};
    final observation = EmergencyObservation(
      active,
      observedAt,
      region: region,
      confirmed: true,
      isPossible: active && (possible == true || possible == 'true'),
      noticeText: data['noticeText'] as String? ?? '',
      scope: scope,
      affectedRaions: affectedRaions,
    );
    return observation.isValidAt(now)
        ? EmergencyPush(observation, expiresAt)
        : null;
  }
}
