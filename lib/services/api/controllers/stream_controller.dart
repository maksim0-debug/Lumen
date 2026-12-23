import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../app_logger.dart';
import '../../../models/dtek_region.dart';
import '../../../models/emergency_status.dart';
import '../../../models/kyiv_oblast_raion.dart';
import '../../../models/schedule_status.dart';
import '../../emergency_relevance_evaluator.dart';
import '../../emergency_status_service.dart';
import '../../power_monitor_service.dart';
import '../../schedule_sync_service.dart';

/// Builds the canonical REST & SSE JSON payload for [EmergencyStatus].
Map<String, dynamic> buildEmergencyStatusPayload(
  EmergencyStatus status, {
  DateTime? now,
  int? nowMs,
}) {
  final effectiveNowMs =
      nowMs ?? (now ?? DateTime.now()).millisecondsSinceEpoch;
  final isFresh = status.isFreshAt(effectiveNowMs);
  final isActive = isFresh && status.active == true;
  final isPossible = isFresh && status.active == true && status.isPossible;
  final state = !isFresh || status.active == null
      ? 'unknown'
      : (status.active == true
          ? (status.isPossible ? 'possible' : 'active')
          : 'inactive');

  final effectiveScope =
      isActive ? EmergencyRelevanceEvaluator.resolveEffectiveScope(status) : null;
  final affectedRaions = effectiveScope != null
      ? KyivOblastRaion.values
          .where(effectiveScope.affectedRaions.contains)
          .map((r) => r.id)
          .toList(growable: false)
      : const <String>[];

  return {
    'region': status.region.id,
    'is_active': isActive,
    'is_fresh': isFresh,
    'is_possible': isPossible,
    'state': state,
    'scope': effectiveScope?.scope.id,
    'affected_raions': affectedRaions,
    'notice_text': status.noticeText,
    'observed_at': status.observedAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(status.observedAt, isUtc: true)
            .toIso8601String()
        : null,
    'changed_at': status.changedAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(status.changedAt, isUtc: true)
            .toIso8601String()
        : null,
    'seen_at': status.seenAt > 0
        ? DateTime.fromMillisecondsSinceEpoch(status.seenAt, isUtc: true)
            .toIso8601String()
        : null,
  };
}

/// Server-Sent Events (SSE) controller for real-time state streaming over HTTP.
/// Endpoint: GET /api/v1/stream
class SseStreamController {
  final PowerMonitorService _powerMonitor;
  final EmergencyStatusService _emergencyStatusService;
  final DateTime Function() _nowProvider;
  final Set<HttpResponse> _clients = {};
  Timer? _heartbeatTimer;
  void Function(String status)? _listener;
  StreamSubscription<Map<String, FullSchedule>>? _scheduleSubscription;
  StreamSubscription<EmergencyStatus>? _emergencySubscription;
  EmergencyStatus? _lastEmergencyStatus;
  bool _disposed = false;

  SseStreamController({
    PowerMonitorService? powerMonitor,
    EmergencyStatusService? emergencyStatusService,
    DateTime Function()? nowProvider,
  })  : _powerMonitor = powerMonitor ?? PowerMonitorService(),
        _emergencyStatusService =
            emergencyStatusService ?? EmergencyStatusService(),
        _nowProvider = nowProvider ?? DateTime.now {
    _initListener();
    _startHeartbeat();
  }

  void _initListener() {
    _listener = (status) {
      final snapshot = _powerMonitor.snapshot;
      broadcast('power_status', {
        'state': status,
        'reason': snapshot.reason.name,
        'reason_message': snapshot.reason.userMessage,
        'is_stale': snapshot.isStale,
        'timestamp': DateTime.now().toUtc().toIso8601String(),
      });
    };
    _powerMonitor.addStatusListener(_listener!);

    _scheduleSubscription =
        ScheduleSyncService.onSyncCompleted.listen((schedules) {
      final regions = schedules.keys
          .map((k) => parseQualifiedGroup(k).region)
          .toSet();
      final regionLabel = regions.length == 1
          ? regions.first.id
          : regions.length > 1
              ? 'mixed'
              : DtekRegion.krem.id;
      broadcast('schedule_updated', {
        'timestamp': DateTime.now().toUtc().toIso8601String(),
        'region': regionLabel,
        'groups_count': schedules.length,
        'source': 'dtek_sync',
      });
    });

    _emergencySubscription = _emergencyStatusService.changes.listen((status) {
      _lastEmergencyStatus = status;
      broadcast(
        'emergency_status',
        buildEmergencyStatusPayload(status, now: _nowProvider()),
      );
    });
  }

  void _startHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      _sendHeartbeat();
    });
  }

  void _sendHeartbeat() {
    if (_clients.isEmpty) return;

    final deadClients = <HttpResponse>[];
    for (final client in _clients) {
      try {
        client.write(': ping\n\n');
      } catch (_) {
        deadClients.add(client);
      }
    }

    for (final dead in deadClients) {
      _clients.remove(dead);
      try {
        dead.close();
      } catch (_) {}
    }
  }

  /// Handles incoming SSE subscription request.
  Future<void> handleStream(HttpRequest request) async {
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    response.bufferOutput = false;

    response.headers.contentType =
        ContentType('text', 'event-stream', charset: 'utf-8');
    response.headers.set('Cache-Control', 'no-cache, no-transform');
    response.headers.set('Connection', 'keep-alive');
    response.headers.set('X-Accel-Buffering', 'no');
    response.headers.set('Access-Control-Allow-Origin', '*');
    response.headers.set('Access-Control-Allow-Methods', 'GET, OPTIONS');
    response.headers.set('Access-Control-Allow-Headers',
        'Origin, X-Requested-With, Content-Type, Accept, Authorization');

    var clientDisconnected = false;

    // Clean up when client disconnects
    response.done.then((_) {
      clientDisconnected = true;
      if (_clients.remove(response)) {
        AppLogger.d(
            'SSE client disconnected. Active clients: ${_clients.length}',
            tag: 'SseStreamController');
      }
    }).catchError((_) {
      clientDisconnected = true;
      _clients.remove(response);
    });

    EmergencyStatus emergencyStatus;
    try {
      emergencyStatus = await _emergencyStatusService.read();
    } catch (e) {
      AppLogger.w(
          'Failed to read initial emergency status for SSE client: $e',
          tag: 'SseStreamController');
      emergencyStatus = const EmergencyStatus();
    }

    if (_disposed || clientDisconnected) {
      try {
        await response.close();
      } catch (_) {}
      return;
    }

    if (_lastEmergencyStatus != null &&
        _lastEmergencyStatus!.seenAt > emergencyStatus.seenAt) {
      emergencyStatus = _lastEmergencyStatus!;
    }

    _clients.add(response);
    AppLogger.d('SSE client connected. Active clients: ${_clients.length}',
        tag: 'SseStreamController');

    // 1. Initial connection acknowledgement
    final initialPayload = {
      'status': 'connected',
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'active_clients': _clients.length,
    };
    response.write('event: connected\ndata: ${jsonEncode(initialPayload)}\n\n');

    // 2. Immediate current power status dispatch
    final snapshot = _powerMonitor.snapshot;
    final currentPayload = {
      'state': _powerMonitor.effectiveState.toSerializedString(),
      'reason': snapshot.reason.name,
      'reason_message': snapshot.reason.userMessage,
      'is_stale': snapshot.isStale,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
    };
    response
        .write('event: power_status\ndata: ${jsonEncode(currentPayload)}\n\n');

    // 3. Immediate current emergency status dispatch
    final emergencyPayload =
        buildEmergencyStatusPayload(emergencyStatus, now: _nowProvider());
    response.write(
        'event: emergency_status\ndata: ${jsonEncode(emergencyPayload)}\n\n');

    try {
      await response.flush();
    } catch (_) {
      _clients.remove(response);
      return;
    }
  }

  /// Broadcasts an event to all connected SSE clients.
  void broadcast(String event, Map<String, dynamic> data) {
    if (_disposed || _clients.isEmpty) return;

    final message = 'event: $event\ndata: ${jsonEncode(data)}\n\n';
    final deadClients = <HttpResponse>[];

    for (final client in _clients) {
      try {
        client.write(message);
      } catch (_) {
        deadClients.add(client);
      }
    }

    for (final dead in deadClients) {
      _clients.remove(dead);
      try {
        dead.close();
      } catch (_) {}
    }
  }

  /// Closes all active client connections and disposes resources.
  void dispose() {
    _disposed = true;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    if (_listener != null) {
      _powerMonitor.removeStatusListener(_listener!);
      _listener = null;
    }
    _scheduleSubscription?.cancel();
    _scheduleSubscription = null;
    _emergencySubscription?.cancel();
    _emergencySubscription = null;

    for (final client in _clients) {
      try {
        client.close();
      } catch (_) {}
    }
    _clients.clear();
  }
}
