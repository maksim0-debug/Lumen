import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models/dtek_region.dart';
import '../models/emergency_status.dart';
import '../models/kyiv_oblast_raion.dart';
import '../models/schedule_status.dart';
import 'app_logger.dart';
import 'dtek_snapshot.dart';
import 'emergency_status_parser.dart';
import 'emergency_status_service.dart';
import 'history_service.dart';
import 'schedule_clock.dart';

/// Lightweight, zero-WebView fallback schedule client powered by the community
/// `uapowerguardkit/outage-data-ua` JSON repository (and its clean mirror
/// `osinniy/outage-data-ua-clean`).
///
/// Sits between [WorkerScheduleService] (~2 KiB) and the heavy WebView-based
/// [ParserService], keeping Android battery usage minimal even when the primary
/// Worker API is temporarily unavailable or stale.
class OutageDataUaService {
  static const int maxResponseBytes = 1024 * 1024; // 1 MiB cap.
  static const Duration _maxFutureDrift = Duration(minutes: 5);
  static const Duration _maxLastUpdatedAge = Duration(hours: 36);

  final DtekRegion region;
  final List<Uri> urls;
  final HistoryService history;
  final EmergencyStatusService? emergencyStatus;
  final DateTime Function() now;
  final Future<Object?> Function(Uri uri)? request;

  OutageDataUaService({
    this.region = DtekRegion.krem,
    List<Uri>? urls,
    HistoryService? history,
    this.emergencyStatus,
    DateTime Function()? now,
    this.request,
  })  : urls = urls ??
            DtekRegionConfig.forRegion(region)
                .outageDataUaUrls
                .map(Uri.parse)
                .toList(growable: false),
        history = history ?? HistoryService(),
        now = now ?? ScheduleClock.now;

  static bool _isTransportError(Object error) =>
      error is SocketException ||
      error is TimeoutException ||
      error is HandshakeException;

  Future<Object?> _get(Uri uri) async {
    if (request != null) return request!(uri);
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      return await (() async {
        final req = await client.getUrl(uri);
        req.followRedirects = true;
        req.maxRedirects = 3;
        req.headers.set(HttpHeaders.acceptHeader, 'application/json');
        req.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        final response = await req.close();
        if (response.statusCode != 200) {
          await response.drain<void>();
          throw HttpException('outage-data-ua HTTP ${response.statusCode}');
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in response) {
          if (builder.length + chunk.length > maxResponseBytes) {
            throw const FormatException(
                'outage-data-ua response exceeds 1 MiB limit');
          }
          builder.add(chunk);
        }
        return jsonDecode(utf8.decode(builder.takeBytes()));
      })()
          .timeout(const Duration(seconds: 8));
    } finally {
      client.close(force: true);
    }
  }

  static int _parseLastUpdatedMs(Map raw, DateTime current) {
    String? iso;
    final direct = raw['lastUpdated'];
    if (direct is String && direct.trim().isNotEmpty) {
      iso = direct.trim();
    } else {
      final status = raw['lastUpdateStatus'];
      if (status is Map &&
          status['at'] is String &&
          (status['at'] as String).trim().isNotEmpty) {
        iso = (status['at'] as String).trim();
      }
    }
    if (iso == null) {
      throw const FormatException(
          'Missing outage-data-ua lastUpdated timestamp');
    }
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) {
      throw const FormatException(
          'Invalid outage-data-ua lastUpdated timestamp');
    }
    final ms = parsed.millisecondsSinceEpoch;
    final nowMs = current.millisecondsSinceEpoch;
    if (ms > nowMs + _maxFutureDrift.inMilliseconds) {
      throw const FormatException(
          'outage-data-ua lastUpdated timestamp is in the future');
    }
    if (nowMs - ms > _maxLastUpdatedAge.inMilliseconds) {
      throw const FormatException(
          'outage-data-ua lastUpdated timestamp is too old');
    }
    return ms;
  }

  /// Parses and validates an `outage-data-ua` JSON payload without side effects.
  ///
  /// `uapowerguardkit/outage-data-ua` commits only on schedule/attention diff,
  /// so `lastUpdated` may legitimately be hours old during quiet periods while
  /// `fact.today` is still current. Emergency observations are strictly clamped
  /// to `min(now, lastUpdated)` and omitted when older than
  /// [EmergencyObservation.maxAge] (15 minutes).
  static ({DtekSnapshot snapshot, EmergencyObservation? emergency})
      parsePayload(
    Object? raw, {
    required DtekRegion region,
    required DateTime now,
    int? observedAtMs,
  }) {
    if (raw is! Map) {
      throw const FormatException('outage-data-ua payload must be a JSON map');
    }
    final config = DtekRegionConfig.forRegion(region);
    final expectedRegionId = config.outageDataUaRegionId;
    if (expectedRegionId != null && raw['regionId'] != expectedRegionId) {
      throw FormatException(
          'outage-data-ua regionId mismatch (expected $expectedRegionId)');
    }
    final status = raw['lastUpdateStatus'];
    if (status is Map && status['ok'] == false) {
      throw FormatException(
          'outage-data-ua upstream parse failed (code: ${status['code']})');
    }
    final lastUpdatedMs = _parseLastUpdatedMs(raw, now);
    final fact = raw['fact'];
    if (fact is! Map) {
      throw const FormatException('Missing fact object in outage-data-ua JSON');
    }
    final factMap = fact is Map<String, dynamic>
        ? fact
        : Map<String, dynamic>.from(fact);
    final snapshot = DtekSnapshot.fromMap(
      factMap,
      config.staticGroups,
      now: now,
      region: region,
    );

    final nowMs = now.millisecondsSinceEpoch;
    final ceilingMs = observedAtMs ?? nowMs;
    final emergencyObservedAt =
        lastUpdatedMs < ceilingMs ? lastUpdatedMs : ceilingMs;
    final EmergencyObservation? emergency;
    if (nowMs - emergencyObservedAt <= EmergencyObservation.maxAge.inMilliseconds) {
      emergency = _parseAttention(
        raw['attention'],
        region: region,
        observedAt: emergencyObservedAt,
      );
    } else {
      emergency = null;
    }
    return (snapshot: snapshot, emergency: emergency);
  }

  static EmergencyObservation? _parseAttention(
    Object? rawAttention, {
    required DtekRegion region,
    required int observedAt,
  }) {
    String? noticeText;
    if (rawAttention is Map) {
      final rawText = rawAttention['text'];
      if (rawText is String) noticeText = rawText.trim();
    } else if (rawAttention is String) {
      noticeText = rawAttention.trim();
    } else if (rawAttention != null) {
      return null;
    }

    if (noticeText == null || noticeText.isEmpty) {
      return EmergencyObservation(
        false,
        observedAt,
        region: region,
        confirmed: false,
      );
    }

    final parsed = EmergencyStatusParser.analyzeNoticeText(
      noticeText,
      region: region,
    );
    // Mirrors only scrape `/ua/shutdowns` (`.m-attention__text`) and miss
    // homepage `/ua` and `#modal-attention` notices, so an inactive notice
    // (such as routine maintenance text) must NEVER be confirmed=true.
    return EmergencyObservation(
      parsed.active,
      observedAt,
      region: region,
      confirmed: parsed.active,
      isPossible: parsed.active && !parsed.hasGlobal,
      noticeText: noticeText,
      scope: parsed.active ? parsed.scope : null,
      affectedRaions: parsed.active && parsed.scope != EmergencyScope.global
          ? parsed.affectedRaions
          : const <KyivOblastRaion>{},
    );
  }

  /// Fetches schedules for [region] across configured `outage-data-ua` mirrors,
  /// persists them monotonically to SQLite, and records emergency attention.
  Future<Map<String, FullSchedule>> fetch() async {
    if (urls.isEmpty) {
      throw StateError('No outage-data-ua URLs configured for ${region.id}');
    }
    ({DtekSnapshot snapshot, EmergencyObservation? emergency})? parsed;
    DateTime? fetchedAt;
    var usedMirrorIndex = 0;
    Object? lastError;

    // Phase 1: network fetch and strict JSON validation across mirrors only.
    for (var i = 0; i < urls.length; i++) {
      final uri = urls[i];
      try {
        final raw = await _get(uri);
        final current = now();
        parsed = parsePayload(
          raw,
          region: region,
          now: current,
          observedAtMs: current.millisecondsSinceEpoch,
        );
        fetchedAt = current;
        usedMirrorIndex = i;
        break;
      } catch (error) {
        lastError = error;
        AppLogger.w(
          'outage-data-ua source[${i + 1}/${urls.length}] failed for ${region.id} (${error.runtimeType})',
          tag: 'ScheduleSync',
        );
        if (_isTransportError(error) &&
            i + 1 < urls.length &&
            uri.host == urls[i + 1].host) {
          AppLogger.w(
            'Skipping mirror #${i + 2} for ${region.id}: same host (${uri.host}) transport failure',
            tag: 'ScheduleSync',
          );
          break;
        }
      }
    }

    if (parsed == null || fetchedAt == null) {
      throw lastError ??
          StateError('All outage-data-ua sources failed for ${region.id}');
    }

    if (usedMirrorIndex > 0) {
      AppLogger.i(
        'outage-data-ua primary failed for ${region.id}; succeeded via mirror #${usedMirrorIndex + 1}',
        tag: 'ScheduleSync',
      );
    }

    // Phase 2: local persistence (isolated from mirror retries).
    // Observe emergency independently of schedule watermark rejection, matching
    // ParserService and WorkerScheduleService.
    if (parsed.emergency != null) {
      await _observeEmergency(parsed.emergency!, fetchedAt);
    }

    try {
      await history.persistSnapshot(
        schedules: parsed.snapshot.schedules,
        todayDate: parsed.snapshot.todayDate,
        tomorrowDate: parsed.snapshot.tomorrowDate,
        dtekUpdatedAt: parsed.snapshot.update,
        region: region,
      );
    } on FormatException catch (error) {
      // Watermark rejection means local SQLite already holds a newer snapshot
      // (e.g. from an earlier FCM push). Retain local state without waking Tier 3.
      AppLogger.w(
        'outage-data-ua snapshot rejected by local watermark (${region.id}); retaining newer local state',
        tag: 'ScheduleSync',
        error: error,
      );
    }

    final stored = await history.getLastKnownSchedules(region: region);
    final result = stored.isNotEmpty
        ? stored
        : {
            for (final entry in parsed.snapshot.schedules.entries)
              qualifyGroup(region, entry.key): entry.value,
          };
    if (result.isEmpty) {
      throw const FormatException('No usable outage-data-ua schedules');
    }
    return result;
  }

  Future<void> _observeEmergency(
    EmergencyObservation observation,
    DateTime current,
  ) async {
    final nowMs = current.millisecondsSinceEpoch;
    if (!observation.isValidAt(nowMs)) return;
    try {
      final service = emergencyStatus ?? EmergencyStatusService();
      if (!observation.active) {
        // Mirror fallback does not scrape DTEK homepage `/ua` or `#modal-attention`,
        // so it must never cancel a fresh active emergency from Worker/FCM/direct DTEK.
        final existing = await service.read(region: region);
        if (existing.active == true && existing.isFreshAt(nowMs)) {
          return;
        }
      }
      await service.observe(observation, now: nowMs);
    } catch (error) {
      AppLogger.w(
        'Cannot persist outage-data-ua emergency observation (${region.id})',
        tag: 'ScheduleSync',
        error: error.runtimeType,
      );
    }
  }
}
