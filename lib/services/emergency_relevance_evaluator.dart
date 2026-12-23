import 'package:flutter/foundation.dart';

import '../models/address_models.dart';
import '../models/dtek_region.dart';
import '../models/emergency_status.dart';
import '../models/kyiv_oblast_raion.dart';
import 'emergency_status_parser.dart';
import 'kyiv_oblast_raion_directory.dart';

/// Visual presentation category for the home screen emergency alert banner.
enum EmergencyBannerDisplayKind {
  /// Hidden because the active outage is strictly in other raion(s).
  hidden,

  /// Confirmed emergency directly affecting the user's single resolved raion.
  confirmedUserRaion,

  /// Partial/local emergency or accident directly affecting the user's raion.
  partialUserRaion,

  /// Region-wide confirmed emergency (whole Kyiv Oblast or Kyiv city).
  global,

  /// Fail-open fallback ("Можливі екстрені відключення"): no active address,
  /// unknown/unmapped settlement, homonymous settlement overlap, or unscoped notice.
  fallbackPossible,
}

/// Complete, UI-ready presentation state for [EmergencyAlertBanner].
@immutable
class EmergencyBannerPresentation {
  final bool isVisible;
  final EmergencyBannerDisplayKind kind;
  final String title;
  final String subtitle;
  final KyivOblastRaion? matchedRaion;
  final Set<KyivOblastRaion> affectedRaions;
  final String? dialogContextNote;
  final bool isAmbiguousAddressMatch;

  const EmergencyBannerPresentation({
    required this.isVisible,
    required this.kind,
    required this.title,
    required this.subtitle,
    this.matchedRaion,
    this.affectedRaions = const <KyivOblastRaion>{},
    this.dialogContextNote,
    this.isAmbiguousAddressMatch = false,
  });

  static const EmergencyBannerPresentation hidden = EmergencyBannerPresentation(
    isVisible: false,
    kind: EmergencyBannerDisplayKind.hidden,
    title: '',
    subtitle: '',
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EmergencyBannerPresentation &&
          isVisible == other.isVisible &&
          kind == other.kind &&
          title == other.title &&
          subtitle == other.subtitle &&
          matchedRaion == other.matchedRaion &&
          setEquals(affectedRaions, other.affectedRaions) &&
          dialogContextNote == other.dialogContextNote &&
          isAmbiguousAddressMatch == other.isAmbiguousAddressMatch;

  @override
  int get hashCode => Object.hash(
        isVisible,
        kind,
        title,
        subtitle,
        matchedRaion,
        Object.hashAll(affectedRaions),
        dialogContextNote,
        isAmbiguousAddressMatch,
      );
}

/// Notification filter & copy decision for [EmergencyNotificationService].
@immutable
class EmergencyNotificationDecision {
  final bool shouldNotify;
  final bool isActiveForUser;
  final String title;
  final String body;
  final Set<KyivOblastRaion> matchedRaions;

  const EmergencyNotificationDecision({
    required this.shouldNotify,
    this.isActiveForUser = false,
    required this.title,
    required this.body,
    this.matchedRaions = const <KyivOblastRaion>{},
  });

  static const EmergencyNotificationDecision suppress =
      EmergencyNotificationDecision(
    shouldNotify: false,
    isActiveForUser: false,
    title: '',
    body: '',
  );
}

/// Pure, deterministic evaluator that determines whether a regional DTEK
/// emergency notice is relevant to the currently viewed address (for UI) or
/// the user's monitored addresses (for notifications), always failing open
/// whenever location or notice scope cannot be established with certainty.
class EmergencyRelevanceEvaluator {
  EmergencyRelevanceEvaluator._();

  /// Resolves the effective `(scope, affectedRaions, isPartialWording)` for
  /// [status], honoring server/parser metadata first and falling back to
  /// parsing [status.noticeText] for legacy cached rows or older push payloads.
  static ({
    EmergencyScope scope,
    Set<KyivOblastRaion> affectedRaions,
    bool isPartialWording,
  }) resolveEffectiveScope(EmergencyStatus status) {
    final parsedFromText = status.noticeText.trim().isNotEmpty
        ? EmergencyStatusParser.analyzeNoticeText(
            status.noticeText,
            region: status.region,
          )
        : null;

    if (!status.isPossible) {
      return (
        scope: EmergencyScope.global,
        affectedRaions: const <KyivOblastRaion>{},
        isPartialWording: false,
      );
    }

    // Prefer explicit metadata from Worker / fresh parser when present.
    if (status.scope != null) {
      final scope = status.scope!;
      final raions = status.affectedRaions.isNotEmpty
          ? status.affectedRaions
          : (parsedFromText?.affectedRaions ?? const <KyivOblastRaion>{});
      final effectiveScope =
          scope == EmergencyScope.raions && raions.isEmpty
              ? EmergencyScope.oblastPartial
              : scope;
      return (
        scope: effectiveScope,
        affectedRaions: effectiveScope == EmergencyScope.global
            ? const <KyivOblastRaion>{}
            : raions,
        isPartialWording: parsedFromText?.isPartialWording ?? true,
      );
    }

    if (parsedFromText != null && parsedFromText.active) {
      return (
        scope: parsedFromText.scope ?? EmergencyScope.oblastPartial,
        affectedRaions: parsedFromText.affectedRaions,
        isPartialWording: parsedFromText.isPartialWording,
      );
    }

    return (
      scope: EmergencyScope.oblastPartial,
      affectedRaions: const <KyivOblastRaion>{},
      isPartialWording: true,
    );
  }

  /// Evaluates how [status] should be presented on the home screen for
  /// [activeAddress].
  static EmergencyBannerPresentation evaluateForBanner({
    required EmergencyStatus status,
    required bool isStale,
    required SavedAddress? activeAddress,
    bool hideBanner = false,
  }) {
    if (hideBanner || status.active != true) {
      return EmergencyBannerPresentation.hidden;
    }

    final resolved = resolveEffectiveScope(status);

    // Global emergency (whole Kyiv Oblast or Kyiv city).
    if (resolved.scope == EmergencyScope.global) {
      return EmergencyBannerPresentation(
        isVisible: true,
        kind: EmergencyBannerDisplayKind.global,
        title: isStale
            ? 'Останні дані: екстрені відключення'
            : 'Зараз діють екстрені відключення',
        subtitle: isStale
            ? 'Не вдалося отримати актуальні дані'
            : 'Можливі відхилення від графіків',
      );
    }

    // Kyiv city (KEM) does not yet perform sub-city district filtering.
    if (status.region != DtekRegion.krem) {
      return EmergencyBannerPresentation(
        isVisible: true,
        kind: EmergencyBannerDisplayKind.fallbackPossible,
        title: isStale
            ? 'Останні дані: можливі екстрені відключення'
            : 'Можливі екстрені відключення',
        subtitle: isStale
            ? 'Не вдалося отримати актуальні дані'
            : 'Можливі відхилення від графіків',
      );
    }

    // Kyiv Oblast (KREM): resolve currently viewed address raion(s).
    final relevantAddress =
        activeAddress?.region == DtekRegion.krem ? activeAddress : null;
    final userRaions =
        KyivOblastRaionDirectory.resolveRaionsForAddress(relevantAddress);

    if (resolved.scope == EmergencyScope.raions &&
        resolved.affectedRaions.isNotEmpty) {
      // Only suppress when we KNOW the user's raion(s) and NONE intersect.
      if (userRaions.isNotEmpty) {
        final overlap = userRaions.intersection(resolved.affectedRaions);
        if (overlap.isEmpty) {
          return EmergencyBannerPresentation.hidden;
        }

        // Exact single-raion match (unambiguous settlement or user override).
        if (userRaions.length == 1) {
          final raion = userRaions.single;
          final cityDisplay = relevantAddress?.city.trim() ?? '';
          final contextNote = cityDisplay.isNotEmpty
              ? '${raion.fullName} ($cityDisplay)'
              : raion.fullName;

          if (resolved.isPartialWording) {
            return EmergencyBannerPresentation(
              isVisible: true,
              kind: EmergencyBannerDisplayKind.partialUserRaion,
              title: isStale
                  ? 'Останні дані: екстрені у вашому районі'
                  : 'Екстрені відключення у вашому районі',
              subtitle: isStale
                  ? 'Не вдалося отримати актуальні дані'
                  : 'Частково у ${raion.locativeShortName} · графіки не діють',
              matchedRaion: raion,
              affectedRaions: resolved.affectedRaions,
              dialogContextNote: contextNote,
            );
          }

          return EmergencyBannerPresentation(
            isVisible: true,
            kind: EmergencyBannerDisplayKind.confirmedUserRaion,
            title: isStale
                ? 'Останні дані: екстрені у вашому районі'
                : 'Екстрені відключення у вашому районі',
            subtitle: isStale
                ? 'Не вдалося отримати актуальні дані'
                : '${raion.shortName} · графіки не діють',
            matchedRaion: raion,
            affectedRaions: resolved.affectedRaions,
            dialogContextNote: contextNote,
          );
        }

        // Homonymous settlement (2+ possible raions) with non-empty overlap:
        // fail-open to "possible" with helpful district hint.
        final shortOverlap = KyivOblastRaion.formatShortList(overlap);
        final cityDisplay = relevantAddress?.city.trim() ?? '';
        return EmergencyBannerPresentation(
          isVisible: true,
          kind: EmergencyBannerDisplayKind.fallbackPossible,
          title: isStale
              ? 'Останні дані: можливі екстрені відключення'
              : 'Можливі екстрені відключення',
          subtitle: isStale
              ? 'Не вдалося отримати актуальні дані'
              : '$shortOverlap · уточніть район адреси',
          affectedRaions: resolved.affectedRaions,
          dialogContextNote: cityDisplay.isNotEmpty
              ? '$cityDisplay — кілька районів області (зачеплено: $shortOverlap)'
              : null,
          isAmbiguousAddressMatch: true,
        );
      }

      // No saved address or unmapped settlement: show fallback with affected raions hint!
      final shortList = KyivOblastRaion.formatShortList(resolved.affectedRaions);
      return EmergencyBannerPresentation(
        isVisible: true,
        kind: EmergencyBannerDisplayKind.fallbackPossible,
        title: isStale
            ? 'Останні дані: можливі екстрені відключення'
            : 'Можливі екстрені відключення',
        subtitle: isStale
            ? 'Не вдалося отримати актуальні дані'
            : '$shortList · можливі відхилення',
        affectedRaions: resolved.affectedRaions,
      );
    }

    // Unscoped partial/local emergency (e.g., "частково у Київській області"):
    // fail-open fallback identical to legacy behavior.
    return EmergencyBannerPresentation(
      isVisible: true,
      kind: EmergencyBannerDisplayKind.fallbackPossible,
      title: isStale
          ? 'Останні дані: можливі екстрені відключення'
          : 'Можливі екстрені відключення',
      subtitle: isStale
          ? 'Не вдалося отримати актуальні дані'
          : 'Можливі відхилення від графіків',
      affectedRaions: resolved.affectedRaions,
    );
  }

  /// Evaluates whether a push/local notification should be shown for [status]
  /// given the user's saved addresses and returns localized title/body copy.
  static EmergencyNotificationDecision evaluateForNotification({
    required EmergencyStatus status,
    required List<SavedAddress> savedAddresses,
    SavedAddress? activeAddress,
    EmergencyStatus? previousStatus,
  }) {
    final active = status.active;
    if (active == null) return EmergencyNotificationDecision.suppress;

    final targetRegion = status.region;
    final scopeSuffix = targetRegion == DtekRegion.kem ? ' у Києві' : '';

    // Cancellation path: if KREM has monitored addresses with known raions and
    // the previous active outage did NOT affect any of them, suppress noise.
    if (!active) {
      if (targetRegion == DtekRegion.krem && previousStatus?.active == true) {
        final prevDecision = evaluateForNotification(
          status: previousStatus!,
          savedAddresses: savedAddresses,
          activeAddress: activeAddress,
        );
        if (!prevDecision.shouldNotify) {
          return EmergencyNotificationDecision.suppress;
        }
        if (prevDecision.matchedRaions.isNotEmpty) {
          final raionLabel =
              KyivOblastRaion.formatShortList(prevDecision.matchedRaions);
          return EmergencyNotificationDecision(
            shouldNotify: true,
            title: 'Екстрені відключення скасовано ($raionLabel)',
            body:
                'ДТЕК повідомляє про скасування екстрених відключень у $raionLabel.',
            matchedRaions: prevDecision.matchedRaions,
          );
        }
      }
      return EmergencyNotificationDecision(
        shouldNotify: true,
        title: 'Екстрені відключення скасовано$scopeSuffix',
        body:
            'ДТЕК повідомляє про скасування екстрених відключень$scopeSuffix.',
      );
    }

    final resolved = resolveEffectiveScope(status);

    // Region-wide global emergency or Kyiv city: standard immediate notification.
    if (resolved.scope == EmergencyScope.global ||
        targetRegion != DtekRegion.krem) {
      final isPossible = status.isPossible;
      return EmergencyNotificationDecision(
        shouldNotify: true,
        isActiveForUser: true,
        title: isPossible
            ? 'Можливі екстрені відключення$scopeSuffix'
            : 'Екстрені відключення$scopeSuffix',
        body: isPossible
            ? 'ДТЕК повідомляє про можливі або локальні відключення$scopeSuffix. Перевірте повідомлення ДТЕК.'
            : 'ДТЕК повідомляє про екстрені відключення$scopeSuffix. Можливі відхилення від графіків.',
      );
    }

    // KREM raion-scoped emergency: inspect user's monitored KREM addresses.
    if (resolved.scope == EmergencyScope.raions &&
        resolved.affectedRaions.isNotEmpty) {
      final kremAddresses = savedAddresses
          .where((a) => a.region == DtekRegion.krem)
          .toList(growable: false);
      final notifyEnabled =
          kremAddresses.where((a) => a.notifyOutages).toList(growable: false);
      final monitored = notifyEnabled.isNotEmpty
          ? notifyEnabled
          : (activeAddress != null && activeAddress.region == DtekRegion.krem
              ? [activeAddress]
              : kremAddresses);

      if (monitored.isNotEmpty) {
        var hasUnknownAddress = false;
        final userRaions = <KyivOblastRaion>{};
        var hasExactMatch = false;

        for (final addr in monitored) {
          final resolvedRaions =
              KyivOblastRaionDirectory.resolveRaionsForAddress(addr);
          if (resolvedRaions.isEmpty) {
            hasUnknownAddress = true;
          } else {
            userRaions.addAll(resolvedRaions);
            if (resolvedRaions.length == 1 &&
                resolved.affectedRaions.contains(resolvedRaions.single)) {
              hasExactMatch = true;
            }
          }
        }

        final overlap = KyivOblastRaion.parseSet(
          userRaions.intersection(resolved.affectedRaions),
        );

        final prevDecision = previousStatus?.active == true
            ? evaluateForNotification(
                status: previousStatus!,
                savedAddresses: savedAddresses,
                activeAddress: activeAddress,
              )
            : null;

        if (overlap.isEmpty && !hasUnknownAddress) {
          // User's raion was previously affected, and the outage moved to other
          // raions only -> inform the user that their raion is cleared!
          if (prevDecision != null &&
              prevDecision.shouldNotify &&
              prevDecision.matchedRaions.isNotEmpty) {
            final clearedLabel =
                KyivOblastRaion.formatShortList(prevDecision.matchedRaions);
            return EmergencyNotificationDecision(
              shouldNotify: true,
              title: 'Екстрені відключення скасовано ($clearedLabel)',
              body:
                  'ДТЕК повідомляє про скасування екстрених відключень ($clearedLabel).',
              matchedRaions: const <KyivOblastRaion>{},
            );
          }
          return EmergencyNotificationDecision.suppress;
        }

        if (overlap.isNotEmpty) {
          // Avoid re-notifying a user when another unrelated raion was added/removed
          // while the user's own matched raion set did not change at all.
          if (prevDecision != null &&
              prevDecision.shouldNotify &&
              setEquals(prevDecision.matchedRaions, overlap)) {
            return EmergencyNotificationDecision.suppress;
          }
          final raionLabel = KyivOblastRaion.formatShortList(overlap);
          if (hasExactMatch) {
            return EmergencyNotificationDecision(
              shouldNotify: true,
              isActiveForUser: true,
              title: 'Екстрені відключення · $raionLabel',
              body: resolved.isPartialWording
                  ? 'ДТЕК повідомляє про часткові екстрені або аварійні відключення ($raionLabel). Графіки можуть не діяти.'
                  : 'ДТЕК повідомляє про екстрені відключення ($raionLabel). Можливі відхилення від графіків.',
              matchedRaions: overlap,
            );
          }
          return EmergencyNotificationDecision(
            shouldNotify: true,
            isActiveForUser: true,
            title: 'Можливі екстрені відключення · $raionLabel',
            body:
                'ДТЕК повідомляє про локальні відключення ($raionLabel). Перевірте повідомлення ДТЕК.',
            matchedRaions: overlap,
          );
        }
      }

      // Queue-only user or unmapped address: show fallback with district names.
      final shortList = KyivOblastRaion.formatShortList(resolved.affectedRaions);
      return EmergencyNotificationDecision(
        shouldNotify: true,
        isActiveForUser: true,
        title: 'Можливі екстрені відключення',
        body:
            'ДТЕК повідомляє про локальні відключення ($shortList). Перевірте повідомлення ДТЕК.',
      );
    }

    // Unscoped partial/local emergency: standard fallback notification.
    return const EmergencyNotificationDecision(
      shouldNotify: true,
      isActiveForUser: true,
      title: 'Можливі екстрені відключення',
      body:
          'ДТЕК повідомляє про можливі або локальні відключення. Перевірте повідомлення ДТЕК.',
    );
  }
}
