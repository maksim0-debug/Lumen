import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/services/api/api_response.dart';
import 'package:lumen/services/api/controllers/stream_controller.dart';
import 'package:lumen/services/api/local_api_service.dart';
import 'package:lumen/services/api/openapi_specs.dart';
import 'package:lumen/services/emergency_status_service.dart';

class MockPathProviderPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async => '.';

  @override
  Future<String?> getApplicationSupportPath() async => '.';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ApiResponse Tests', () {
    test('ok factory returns 200 with success: true and valid payload', () {
      final response = ApiResponse.ok(
        {'status': 'online'},
        meta: {'cached': false},
      );

      expect(response.statusCode, HttpStatus.ok);
      expect(response.success, isTrue);

      final map = response.toMap();
      expect(map['success'], isTrue);
      expect(map['data']['status'], 'online');
      expect(map['meta']['cached'], isFalse);
      expect(map.containsKey('timestamp'), isTrue);
    });

    test('badRequest factory returns 400 with error details', () {
      final response = ApiResponse.badRequest(
        'Invalid group parameter',
        code: 'INVALID_GROUP',
        details: {'field': 'group'},
      );

      expect(response.statusCode, HttpStatus.badRequest);
      expect(response.success, isFalse);

      final map = response.toMap();
      expect(map['success'], isFalse);
      expect(map['error']['code'], 'INVALID_GROUP');
      expect(map['error']['message'], 'Invalid group parameter');
      expect(map['error']['details']['field'], 'group');
    });

    test('notFound factory returns 404', () {
      final response = ApiResponse.notFound('Route not found');
      expect(response.statusCode, HttpStatus.notFound);
      expect(response.success, isFalse);
      expect(response.toMap()['error']['code'], 'NOT_FOUND');
    });

    test('internalError factory returns 500 with exception string', () {
      final response = ApiResponse.internalError(
        'Server failed',
        exception: Exception('Database disconnected'),
      );
      expect(response.statusCode, HttpStatus.internalServerError);
      expect(response.success, isFalse);
      expect(response.toMap()['error']['details']['exception'],
          contains('Database disconnected'));
    });
  });

  group('OpenApiSpecs Tests', () {
    test('generates valid OpenAPI 3.0.3 schema with all endpoints', () {
      final spec = OpenApiSpecs.generateSpec(port: 18080);

      expect(spec['openapi'], '3.0.3');
      expect(spec['info']['title'], contains('Lumen'));
      expect(spec['info']['version'], '1.7.2');

      final paths = spec['paths'] as Map<String, dynamic>;
      expect(paths.containsKey('/status'), isTrue);
      expect(paths.containsKey('/emergency'), isTrue);
      expect(paths.containsKey('/health'), isTrue);
      expect(paths.containsKey('/power/current'), isTrue);
      expect(paths.containsKey('/power/events'), isTrue);
      expect(paths.containsKey('/power/intervals'), isTrue);
      expect(paths.containsKey('/schedule/today'), isTrue);
      expect(paths.containsKey('/schedule/tomorrow'), isTrue);
      expect(paths.containsKey('/schedule/countdown'), isTrue);
      expect(paths.containsKey('/schedule/groups'), isTrue);
      expect(paths.containsKey('/schedule/sync'), isTrue);
      expect(paths.containsKey('/history/versions'), isTrue);
      expect(paths.containsKey('/history/export'), isTrue);
      expect(paths.containsKey('/analytics/stats'), isTrue);
      expect(paths.containsKey('/analytics/accuracy'), isTrue);
      expect(paths.containsKey('/analytics/switch-lag'), isTrue);
      expect(paths.containsKey('/analytics/records'), isTrue);
    });

    test('/emergency and /status specs describe emergency status contract', () {
      final spec = OpenApiSpecs.generateSpec(port: 18080);
      final paths = spec['paths'] as Map<String, dynamic>;

      final statusGet = paths['/status']['get'] as Map<String, dynamic>;
      expect(statusGet['description'].toString().toLowerCase(),
          contains('emergency'));

      final streamGet = paths['/stream']['get'] as Map<String, dynamic>;
      expect(streamGet['description'].toString(), contains('emergency_status'));

      final emergencyPath = paths['/emergency'] as Map<String, dynamic>;
      final emergencyGet = emergencyPath['get'] as Map<String, dynamic>;
      expect(emergencyGet['responses']['200']['description'], 'OK');

      final dataProps = emergencyGet['responses']['200']['content']
              ['application/json']['schema']['properties']['data']['properties']
          as Map<String, dynamic>;
      expect(
        dataProps.keys,
        containsAll([
          'is_active',
          'is_fresh',
          'is_possible',
          'state',
          'scope',
          'affected_raions',
          'notice_text',
          'observed_at',
          'changed_at',
          'seen_at',
        ]),
      );
    });
  });

  group('LocalApiService HTTP Server Lifecycle & Routing Tests', () {
    final service = LocalApiService();
    const testPort = 18888;

    setUpAll(() async {
      HttpOverrides.global = null;
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      PathProviderPlatform.instance = MockPathProviderPlatform();
      await service.start(port: testPort);
    });

    tearDownAll(() async {
      await service.stop();
    });

    test('server runs on 127.0.0.1 and test port', () {
      expect(service.isRunning, isTrue);
      expect(service.port, testPort);
      expect(service.lastError, isNull);
      expect(service.uptime.inSeconds >= 0, isTrue);
    });

    test('GET /api/v1/health returns healthy status and metadata', () async {
      final url = Uri.parse('http://127.0.0.1:$testPort/api/v1/health');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      expect(res.headers['access-control-allow-origin'], '*');
      expect(res.headers['content-type'], contains('application/json'));

      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data']['status'], 'healthy');
      expect(body['data']['port'], testPort);
      expect(body['data']['host'], '127.0.0.1');
    });

    test('GET /api/v1/openapi.json returns valid specification', () async {
      final url = Uri.parse('http://127.0.0.1:$testPort/api/v1/openapi.json');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['openapi'], '3.0.3');
    });

    test(
        'GET /api/v1/status returns combined snapshot (power + schedule + countdown)',
        () async {
      final url = Uri.parse('http://127.0.0.1:$testPort/api/v1/status');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('power'), isTrue);
      expect(body['data'].containsKey('schedule_today'), isTrue);
      expect(body['data'].containsKey('countdown'), isTrue);
      expect(body['data'].containsKey('emergency'), isTrue);
    });

    test('OPTIONS pre-flight request returns 204 with CORS headers', () async {
      final request = await HttpClient().openUrl(
        'OPTIONS',
        Uri.parse('http://127.0.0.1:$testPort/api/v1/power/current'),
      );
      final res = await request.close();

      expect(res.statusCode, HttpStatus.noContent);
      expect(res.headers.value('access-control-allow-origin'), '*');
      expect(
          res.headers.value('access-control-allow-methods'), contains('GET'));
    });

    test('GET request with duplicate and trailing slashes is normalized',
        () async {
      final url = Uri.parse('http://127.0.0.1:$testPort/api//v1///health//');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
    });

    test('GET /api/v1/power/current returns power state and sensor snapshot',
        () async {
      final url = Uri.parse('http://127.0.0.1:$testPort/api/v1/power/current');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('state'), isTrue);
      expect(body['data'].containsKey('sensor'), isTrue);
    });

    test('GET /api/v1/power/events returns events list', () async {
      final url =
          Uri.parse('http://127.0.0.1:$testPort/api/v1/power/events?limit=10');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('events'), isTrue);
    });

    test('GET /api/v1/power/intervals returns intervals structure', () async {
      final url =
          Uri.parse('http://127.0.0.1:$testPort/api/v1/power/intervals');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('intervals'), isTrue);
    });

    test('GET /api/v1/schedule/today returns valid schedule payload', () async {
      final url = Uri.parse(
          'http://127.0.0.1:$testPort/api/v1/schedule/today?group=GPV2.1');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data']['group'], 'GPV2.1');
      expect(body['data'].containsKey('is_available'), isTrue);
    });

    test('GET /api/v1/schedule/tomorrow returns tomorrow status', () async {
      final url = Uri.parse(
          'http://127.0.0.1:$testPort/api/v1/schedule/tomorrow?group=GPV2.1');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data']['group'], 'GPV2.1');
      expect(body['data'].containsKey('status'), isTrue);
    });

    test('GET /api/v1/schedule/countdown returns countdown info', () async {
      final url = Uri.parse(
          'http://127.0.0.1:$testPort/api/v1/schedule/countdown?group=GPV2.1');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('has_countdown'), isTrue);
    });

    test('GET /api/v1/schedule/groups returns all 12 groups', () async {
      final url =
          Uri.parse('http://127.0.0.1:$testPort/api/v1/schedule/groups');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data']['total_groups'], 12);
      expect(body['data']['groups'].containsKey('GPV1.1'), isTrue);
      expect(body['data']['groups'].containsKey('GPV6.2'), isTrue);
    });

    test('GET /api/v1/history/versions returns versions data', () async {
      final url = Uri.parse(
          'http://127.0.0.1:$testPort/api/v1/history/versions?group=GPV2.1');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('versions'), isTrue);
    });

    test('GET /api/v1/history/export returns exported database JSON', () async {
      final url = Uri.parse('http://127.0.0.1:$testPort/api/v1/history/export');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
    });

    test('GET /api/v1/analytics/stats returns period stats', () async {
      final url =
          Uri.parse('http://127.0.0.1:$testPort/api/v1/analytics/stats?days=7');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data']['period_days'], 7);
      expect(body['data'].containsKey('total_outage_minutes'), isTrue);
    });

    test('GET /api/v1/analytics/accuracy returns accuracy score', () async {
      final url = Uri.parse(
          'http://127.0.0.1:$testPort/api/v1/analytics/accuracy?days=7');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('accuracy_percentage'), isTrue);
    });

    test('GET /api/v1/analytics/switch-lag returns switch lag metrics',
        () async {
      final url = Uri.parse(
          'http://127.0.0.1:$testPort/api/v1/analytics/switch-lag?days=7');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('avg_on_lag_minutes'), isTrue);
      expect(body['data'].containsKey('avg_off_lag_minutes'), isTrue);
    });

    test('GET /api/v1/analytics/records returns records summary', () async {
      final url =
          Uri.parse('http://127.0.0.1:$testPort/api/v1/analytics/records');
      final res = await http.get(url);

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data'].containsKey('longest_outage'), isTrue);
    });

    test('GET /api/v1/status?group=UNKNOWN returns 400 with INVALID_GROUP',
        () async {
      final url = Uri.parse(
          'http://127.0.0.1:$testPort/api/v1/status?group=UNKNOWN_GROUP');
      final res = await http.get(url);

      expect(res.statusCode, 400);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isFalse);
      expect(body['error']['code'], 'INVALID_GROUP');
    });

    test('Host header with IPv6 format [::1] is accepted', () async {
      final client = HttpClient();
      final req = await client
          .getUrl(Uri.parse('http://127.0.0.1:$testPort/api/v1/health'));
      req.headers.set('host', '[::1]:$testPort');
      final res = await req.close();

      expect(res.statusCode, 200);
    });

    test(
        'POST /api/v1/power/events creates manual event with safe device parsing',
        () async {
      final url = Uri.parse('http://127.0.0.1:$testPort/api/v1/power/events');
      final res = await http.post(
        url,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'status': 'offline',
          'device': 'CustomUPS-100',
        }),
      );

      expect(res.statusCode, 200);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isTrue);
      expect(body['data']['created'], isTrue);
      expect(body['data']['status'], 'offline');
      expect(body['data']['device'], 'CustomUPS-100');
      expect(body['data']['is_manual'], isTrue);
      expect(body['data']['firebase_key'], contains('manual_'));
    });

    test('GET /api/v1/unknown_route returns 404 with structured error',
        () async {
      final url =
          Uri.parse('http://127.0.0.1:$testPort/api/v1/non_existent_route');
      final res = await http.get(url);

      expect(res.statusCode, 404);
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isFalse);
      expect(body['error']['code'], 'ROUTE_NOT_FOUND');
    });
  });

  group('LocalApiService Safe Shutdown & Port Guard Lifecycle Tests', () {
    final service = LocalApiService();
    const cyclePort = 18889;

    test('accessing port while or after stopping does not throw HttpException',
        () async {
      final started = await service.start(port: cyclePort);
      expect(started, isTrue);
      expect(service.isRunning, isTrue);
      expect(service.port, cyclePort);

      // Trigger stop and concurrently verify properties without awaiting completion
      final stopFuture = service.stop();
      expect(service.isRunning, isFalse);
      expect(() => service.port, returnsNormally);
      expect(service.port, cyclePort);

      await stopFuture;
      expect(service.isRunning, isFalse);
      expect(() => service.port, returnsNormally);
      expect(service.port, cyclePort);
    });

    test('rapid sequential stop and start calls do not conflict or throw',
        () async {
      final start1 = await service.start(port: cyclePort);
      expect(start1, isTrue);

      // Rapidly initiate stop followed immediately by start
      final stopFuture = service.stop();
      final startFuture = service.start(port: cyclePort);

      await stopFuture;
      final start2 = await startFuture;
      expect(start2, isTrue);
      expect(service.isRunning, isTrue);
      expect(service.port, cyclePort);

      await service.stop();
      expect(service.isRunning, isFalse);
    });
  });

  group('Canonical Emergency Payload Helper Tests', () {
    test('default unobserved EmergencyStatus produces unknown payload', () {
      final nowMs = DateTime.utc(2026, 12, 4, 12, 0).millisecondsSinceEpoch;
      final payload = buildEmergencyStatusPayload(
        const EmergencyStatus(),
        nowMs: nowMs,
      );

      expect(payload, {
        'region': 'krem',
        'is_active': false,
        'is_fresh': false,
        'is_possible': false,
        'state': 'unknown',
        'scope': null,
        'affected_raions': [],
        'notice_text': '',
        'observed_at': null,
        'changed_at': null,
        'seen_at': null,
      });
      expect(
        LocalApiService.buildEmergencyPayload(
          const EmergencyStatus(),
          now: DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true),
        ),
        payload,
      );
    });

    test('maps inactive, active, possible, and freshness boundaries accurately',
        () {
      final t0 = DateTime.utc(2026, 12, 4, 10, 0).millisecondsSinceEpoch;
      final t1 = DateTime.utc(2026, 12, 4, 10, 5).millisecondsSinceEpoch;

      final inactive = EmergencyStatus(
        active: false,
        observedAt: t1,
        changedAt: t0,
        seenAt: t1,
        isPossible: true, // Defensive check: ignored when active == false
        noticeText: '',
      );
      expect(buildEmergencyStatusPayload(inactive, nowMs: t1), {
        'region': 'krem',
        'is_active': false,
        'is_fresh': true,
        'is_possible': false,
        'state': 'inactive',
        'scope': null,
        'affected_raions': [],
        'notice_text': '',
        'observed_at': '2026-12-04T10:05:00.000Z',
        'changed_at': '2026-12-04T10:00:00.000Z',
        'seen_at': '2026-12-04T10:05:00.000Z',
      });

      final active = EmergencyStatus(
        active: true,
        observedAt: t1,
        changedAt: t0,
        seenAt: t1,
        isPossible: false,
        noticeText: 'Аварійні відключення у м. Київ.',
      );
      expect(buildEmergencyStatusPayload(active, nowMs: t1), {
        'region': 'krem',
        'is_active': true,
        'is_fresh': true,
        'is_possible': false,
        'state': 'active',
        'scope': 'global',
        'affected_raions': [],
        'notice_text': 'Аварійні відключення у м. Київ.',
        'observed_at': '2026-12-04T10:05:00.000Z',
        'changed_at': '2026-12-04T10:00:00.000Z',
        'seen_at': '2026-12-04T10:05:00.000Z',
      });

      final possible = EmergencyStatus(
        active: true,
        observedAt: t1,
        changedAt: t1,
        seenAt: t1,
        isPossible: true,
        noticeText: 'Можливі екстрені відключення.',
      );

      // Exact 30m boundary is still fresh
      final atBoundary = t1 + EmergencyStatus.freshness.inMilliseconds;
      expect(buildEmergencyStatusPayload(possible, nowMs: atBoundary), {
        'region': 'krem',
        'is_active': true,
        'is_fresh': true,
        'is_possible': true,
        'state': 'possible',
        'scope': 'oblast_partial',
        'affected_raions': [],
        'notice_text': 'Можливі екстрені відключення.',
        'observed_at': '2026-12-04T10:05:00.000Z',
        'changed_at': '2026-12-04T10:05:00.000Z',
        'seen_at': '2026-12-04T10:05:00.000Z',
      });

      // 1ms past 30m freshness -> stale -> unknown
      expect(buildEmergencyStatusPayload(possible, nowMs: atBoundary + 1), {
        'region': 'krem',
        'is_active': false,
        'is_fresh': false,
        'is_possible': false,
        'state': 'unknown',
        'scope': null,
        'affected_raions': [],
        'notice_text': 'Можливі екстрені відключення.',
        'observed_at': '2026-12-04T10:05:00.000Z',
        'changed_at': '2026-12-04T10:05:00.000Z',
        'seen_at': '2026-12-04T10:05:00.000Z',
      });

      // Future clock skew beyond +1m is treated as not fresh -> unknown
      final pastSkew = t1 - const Duration(minutes: 1, milliseconds: 1).inMilliseconds;
      final futureSkewResult =
          buildEmergencyStatusPayload(active, nowMs: pastSkew);
      expect(futureSkewResult['is_fresh'], isFalse);
      expect(futureSkewResult['is_active'], isFalse);
      expect(futureSkewResult['state'], 'unknown');
    });
  });

  group('LocalApiService Emergency Endpoint & SSE Streaming Tests', () {
    const emergencyPort = 18890;
    late Database db;
    late EmergencyStatusService emergencyService;
    late DateTime currentNow;
    late LocalApiService apiService;

    setUpAll(() {
      HttpOverrides.global = null;
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      PathProviderPlatform.instance = MockPathProviderPlatform();
    });

    setUp(() async {
      currentNow = DateTime.utc(2026, 12, 4, 14, 0, 0);
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      emergencyService = EmergencyStatusService.forTesting(() async => db);
      apiService = LocalApiService.forTesting(
        emergencyStatusService: emergencyService,
        nowProvider: () => currentNow,
      );
      final started = await apiService.start(port: emergencyPort);
      expect(started, isTrue);
    });

    tearDown(() async {
      await apiService.stop();
      await db.close();
    });

    test('LocalApiService factory supports optional EmergencyStatusService DI',
        () {
      final singleton = LocalApiService();
      final injected =
          LocalApiService(emergencyStatusService: emergencyService);
      expect(identical(singleton, LocalApiService()), isTrue);
      expect(identical(singleton, injected), isFalse);
    });

    test(
        'GET /api/v1/emergency and GET /api/v1/status return unknown, inactive, active, possible, and stale->unknown states',
        () async {
      Future<Map<String, dynamic>> fetchEmergency() async {
        final res = await http.get(
          Uri.parse('http://127.0.0.1:$emergencyPort/api/v1/emergency'),
        );
        expect(res.statusCode, HttpStatus.ok);
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        expect(body['success'], isTrue);
        return body['data'] as Map<String, dynamic>;
      }

      Future<Map<String, dynamic>> fetchStatusEmergency() async {
        final res = await http.get(
          Uri.parse('http://127.0.0.1:$emergencyPort/api/v1/status'),
        );
        expect(res.statusCode, HttpStatus.ok);
        final body = jsonDecode(res.body) as Map<String, dynamic>;
        expect(body['success'], isTrue);
        return body['data']['emergency'] as Map<String, dynamic>;
      }

      final kemUnknown = {
        'region': 'kem',
        'is_active': false,
        'is_fresh': false,
        'is_possible': false,
        'state': 'unknown',
        'scope': null,
        'affected_raions': [],
        'notice_text': '',
        'observed_at': null,
        'changed_at': null,
        'seen_at': null,
      };
      Map<String, dynamic> withRegions(Map<String, dynamic> krem) => {
            ...krem,
            'regions': {'krem': krem, 'kem': kemUnknown},
          };

      // 1. Initial unobserved -> unknown
      final unknownExpected = {
        'region': 'krem',
        'is_active': false,
        'is_fresh': false,
        'is_possible': false,
        'state': 'unknown',
        'scope': null,
        'affected_raions': [],
        'notice_text': '',
        'observed_at': null,
        'changed_at': null,
        'seen_at': null,
      };
      expect(await fetchEmergency(), withRegions(unknownExpected));
      expect(await fetchStatusEmergency(), unknownExpected);

      // 2. Inactive
      final t0 = currentNow.millisecondsSinceEpoch;
      await emergencyService.observe(
        EmergencyObservation(false, t0, confirmed: true),
        now: t0,
      );
      final inactiveExpected = {
        'region': 'krem',
        'is_active': false,
        'is_fresh': true,
        'is_possible': false,
        'state': 'inactive',
        'scope': null,
        'affected_raions': [],
        'notice_text': '',
        'observed_at': '2026-12-04T14:00:00.000Z',
        'changed_at': '2026-12-04T14:00:00.000Z',
        'seen_at': '2026-12-04T14:00:00.000Z',
      };
      expect(await fetchEmergency(), withRegions(inactiveExpected));
      expect(await fetchStatusEmergency(), inactiveExpected);

      // 3. Active
      currentNow = currentNow.add(const Duration(minutes: 2));
      final t1 = currentNow.millisecondsSinceEpoch;
      await emergencyService.observe(
        EmergencyObservation(
          true,
          t1,
          confirmed: true,
          isPossible: false,
          noticeText: 'У Києві застосовані екстрені відключення.',
        ),
        now: t1,
      );
      final activeExpected = {
        'region': 'krem',
        'is_active': true,
        'is_fresh': true,
        'is_possible': false,
        'state': 'active',
        'scope': 'global',
        'affected_raions': [],
        'notice_text': 'У Києві застосовані екстрені відключення.',
        'observed_at': '2026-12-04T14:02:00.000Z',
        'changed_at': '2026-12-04T14:02:00.000Z',
        'seen_at': '2026-12-04T14:02:00.000Z',
      };
      expect(await fetchEmergency(), withRegions(activeExpected));
      expect(await fetchStatusEmergency(), activeExpected);

      // 4. Possible
      currentNow = currentNow.add(const Duration(minutes: 3));
      final t2 = currentNow.millisecondsSinceEpoch;
      await emergencyService.observe(
        EmergencyObservation(
          true,
          t2,
          confirmed: true,
          isPossible: true,
          noticeText: 'Можливі екстрені відключення в області.',
        ),
        now: t2,
      );
      final possibleExpected = {
        'region': 'krem',
        'is_active': true,
        'is_fresh': true,
        'is_possible': true,
        'state': 'possible',
        'scope': 'oblast_partial',
        'affected_raions': [],
        'notice_text': 'Можливі екстрені відключення в області.',
        'observed_at': '2026-12-04T14:05:00.000Z',
        'changed_at': '2026-12-04T14:05:00.000Z',
        'seen_at': '2026-12-04T14:05:00.000Z',
      };
      expect(await fetchEmergency(), withRegions(possibleExpected));
      expect(await fetchStatusEmergency(), possibleExpected);

      // 5. Stale -> unknown (> 30 minutes since t2)
      currentNow = currentNow.add(
        EmergencyStatus.freshness + const Duration(milliseconds: 1),
      );
      final staleExpected = {
        'region': 'krem',
        'is_active': false,
        'is_fresh': false,
        'is_possible': false,
        'state': 'unknown',
        'scope': null,
        'affected_raions': [],
        'notice_text': 'Можливі екстрені відключення в області.',
        'observed_at': '2026-12-04T14:05:00.000Z',
        'changed_at': '2026-12-04T14:05:00.000Z',
        'seen_at': '2026-12-04T14:05:00.000Z',
      };
      expect(await fetchEmergency(), withRegions(staleExpected));
      expect(await fetchStatusEmergency(), staleExpected);

      // 6. Invalid region returns 400 INVALID_REGION
      final invalidRegionRes = await http.get(
        Uri.parse('http://127.0.0.1:$emergencyPort/api/v1/emergency?region=odessa'),
      );
      expect(invalidRegionRes.statusCode, HttpStatus.badRequest);
      expect(jsonDecode(invalidRegionRes.body)['error']['code'],
          'INVALID_REGION');
    });

    test('POST /api/v1/emergency returns 405 Method Not Allowed', () async {
      final res = await http.post(
        Uri.parse('http://127.0.0.1:$emergencyPort/api/v1/emergency'),
      );

      expect(res.statusCode, HttpStatus.methodNotAllowed);
      expect(res.headers['allow'], 'GET');
      final body = jsonDecode(res.body) as Map<String, dynamic>;
      expect(body['success'], isFalse);
      expect(body['error']['code'], 'METHOD_NOT_ALLOWED');
    });

    test(
        'GET /api/v1/stream emits initial emergency_status after power_status and broadcasts live updates',
        () async {
      final t0 = currentNow.millisecondsSinceEpoch;
      await emergencyService.observe(
        EmergencyObservation(
          true,
          t0,
          confirmed: true,
          isPossible: true,
          noticeText: 'Попередження про можливі екстрені відключення.',
        ),
        now: t0,
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:$emergencyPort/api/v1/stream'),
      );
      final res = await req.close();
      expect(res.statusCode, HttpStatus.ok);
      expect(res.headers.contentType?.mimeType, 'text/event-stream');

      final events = <({String event, Map<String, dynamic> data})>[];
      final eventsReady = StreamController<void>.broadcast();
      String? currentEvent;
      String? currentData;

      final sub = res
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (line.startsWith('event: ')) {
          currentEvent = line.substring(7);
        } else if (line.startsWith('data: ')) {
          currentData = line.substring(6);
        } else if (line.isEmpty && currentEvent != null && currentData != null) {
          events.add((
            event: currentEvent!,
            data: jsonDecode(currentData!) as Map<String, dynamic>,
          ));
          currentEvent = null;
          currentData = null;
          eventsReady.add(null);
        }
      });
      addTearDown(() async {
        await sub.cancel();
        await eventsReady.close();
      });

      Future<void> waitForCount(int count) async {
        while (events.length < count) {
          await eventsReady.stream.first.timeout(const Duration(seconds: 5));
        }
      }

      // Initial burst: connected -> power_status -> emergency_status
      await waitForCount(3);
      expect(events[0].event, 'connected');
      expect(events[1].event, 'power_status');
      expect(events[2].event, 'emergency_status');
      expect(events[2].data, {
        'region': 'krem',
        'is_active': true,
        'is_fresh': true,
        'is_possible': true,
        'state': 'possible',
        'scope': 'oblast_partial',
        'affected_raions': [],
        'notice_text': 'Попередження про можливі екстрені відключення.',
        'observed_at': '2026-12-04T14:00:00.000Z',
        'changed_at': '2026-12-04T14:00:00.000Z',
        'seen_at': '2026-12-04T14:00:00.000Z',
      });

      // Live update via EmergencyStatusService.observe
      currentNow = currentNow.add(const Duration(minutes: 1));
      final t1 = currentNow.millisecondsSinceEpoch;
      await emergencyService.observe(
        EmergencyObservation(
          false,
          t1,
          confirmed: true,
          noticeText: '',
        ),
        now: t1,
      );

      await waitForCount(4);
      expect(events[3].event, 'emergency_status');
      expect(events[3].data, {
        'region': 'krem',
        'is_active': false,
        'is_fresh': true,
        'is_possible': false,
        'state': 'inactive',
        'scope': null,
        'affected_raions': [],
        'notice_text': '',
        'observed_at': '2026-12-04T14:01:00.000Z',
        'changed_at': '2026-12-04T14:01:00.000Z',
        'seen_at': '2026-12-04T14:01:00.000Z',
      });
    });

    test('SseStreamController dispose cancels emergency subscription cleanly',
        () async {
      final controller = SseStreamController(
        emergencyStatusService: emergencyService,
        nowProvider: () => currentNow,
      );
      controller.dispose();

      final t0 = currentNow.millisecondsSinceEpoch;
      await expectLater(
        emergencyService.observe(
          EmergencyObservation(true, t0, confirmed: true),
          now: t0,
        ),
        completes,
      );
    });
  });
}
