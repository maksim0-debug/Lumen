import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lumen/models/power_event.dart';
import 'package:lumen/models/power_monitor_status.dart';
import 'package:lumen/services/background_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/telegram_power_monitor_source.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestPathProviderPlatform extends PathProviderPlatform {
  final String dir;
  _TestPathProviderPlatform(this.dir);

  @override
  Future<String?> getApplicationDocumentsPath() async => dir;

  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

String _buildTelegramPageHtml({
  String? title = 'СвітлоБот ⚡ Ірпінь',
  required List<({int id, String datetimeUtc, String bodyHtml})> messages,
  int? beforePostId,
}) {
  final buffer = StringBuffer()
    ..writeln('<!DOCTYPE html><html><body>')
    ..writeln('<div class="tgme_channel_info">');
  if (title != null) {
    buffer.writeln(
        '<div class="tgme_channel_info_header_title"><span dir="auto">$title</span></div>');
  }
  buffer.writeln('</div><section class="tgme_channel_history">');
  if (beforePostId != null) {
    buffer.writeln(
        '<a class="tme_messages_more" data-before="$beforePostId" href="/s/svitlobot_irpin?before=$beforePostId">Load more</a>');
  }
  for (final msg in messages) {
    buffer.writeln('''
<div class="tgme_widget_message_wrap">
  <div class="tgme_widget_message" data-post="svitlobot_irpin/${msg.id}">
    <div class="tgme_widget_message_bubble">
      <div class="tgme_widget_message_text js-message_text" dir="auto">${msg.bodyHtml}</div>
      <div class="tgme_widget_message_footer">
        <span class="tgme_widget_message_meta">
          <a class="tgme_widget_message_date"><time datetime="${msg.datetimeUtc}"></time></a>
        </span>
      </div>
    </div>
  </div>
</div>''');
  }
  buffer.writeln('</section></body></html>');
  return buffer.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TelegramPowerMonitorSource.normalizeChannelUsername', () {
    test('normalizes @username, bare username, and public URL variants', () {
      expect(
        TelegramPowerMonitorSource.normalizeChannelUsername('@svitlobot_irpin'),
        'svitlobot_irpin',
      );
      expect(
        TelegramPowerMonitorSource.normalizeChannelUsername('svitlobot_irpin'),
        'svitlobot_irpin',
      );
      expect(
        TelegramPowerMonitorSource.normalizeChannelUsername(
            'https://t.me/svitlobot_irpin'),
        'svitlobot_irpin',
      );
      expect(
        TelegramPowerMonitorSource.normalizeChannelUsername(
            'https://t.me/s/svitlobot_irpin'),
        'svitlobot_irpin',
      );
      expect(
        TelegramPowerMonitorSource.normalizeChannelUsername(
            'https://telegram.me/svitlobot_irpin/2276?single'),
        'svitlobot_irpin',
      );
      expect(
        TelegramPowerMonitorSource.normalizeChannelUsername(
            't.me/s/svitlobot_kyiv_1'),
        'svitlobot_kyiv_1',
      );
    });

    test('rejects private invite links with privateChannel error code', () {
      for (final input in [
        'https://t.me/+AbCdEfGh1234',
        't.me/joinchat/AAAAAE12345',
        '+AbCdEfGh1234',
        'https://t.me/c/1234567890/42',
      ]) {
        expect(
          () => TelegramPowerMonitorSource.normalizeChannelUsername(input),
          throwsA(
            isA<TelegramChannelException>().having(
              (e) => e.code,
              'code',
              TelegramChannelErrorCode.privateChannel,
            ),
          ),
        );
      }
    });

    test('rejects empty, non-Telegram domains, and invalid usernames', () {
      for (final input in [
        '',
        '   ',
        'https://example.com/svitlobot_irpin',
        'abc', // too short (< 5)
        'svitlobot_bad!',
        '_leading_underscore',
      ]) {
        expect(
          () => TelegramPowerMonitorSource.normalizeChannelUsername(input),
          throwsA(
            isA<TelegramChannelException>().having(
              (e) => e.code,
              'code',
              TelegramChannelErrorCode.invalidFormat,
            ),
          ),
        );
      }
    });
  });

  group('TelegramPowerMonitorSource.resolveEventTimestamp', () {
    test('handles UTC date behind Kyiv date after midnight (winter UTC+2)', () {
      // Real svitlobot_irpin post #2275:
      // 2026-12-24T22:52:49+00:00 UTC == 2026-12-25 00:52:49 Kyiv -> "00:48"
      final ts = TelegramPowerMonitorSource.resolveEventTimestamp(
        postUtcTime: DateTime.parse('2026-12-24T22:52:49+00:00'),
        eventHour: 0,
        eventMinute: 48,
      );
      expect(ts, DateTime(2026, 12, 25, 0, 48));
    });

    test('handles midnight rollover when outage is 23:57 and post is 00:02',
        () {
      // 2026-12-24T22:02:10+00:00 UTC == 2026-12-25 00:02:10 Kyiv -> "23:57" (Dec 24)
      final ts = TelegramPowerMonitorSource.resolveEventTimestamp(
        postUtcTime: DateTime.parse('2026-12-24T22:02:10+00:00'),
        eventHour: 23,
        eventMinute: 57,
      );
      expect(ts, DateTime(2026, 12, 24, 23, 57));
    });

    test('handles summer DST (UTC+3) correctly', () {
      // 2026-07-15T21:10:00Z == 2026-07-16 00:10:00 Kyiv -> "00:05" (July 16)
      final ts = TelegramPowerMonitorSource.resolveEventTimestamp(
        postUtcTime: DateTime.parse('2026-07-15T21:10:00Z'),
        eventHour: 0,
        eventMinute: 5,
      );
      expect(ts, DateTime(2026, 7, 16, 0, 5));
    });
  });

  group('TelegramPowerMonitorSource.parseChannelPage', () {
    test('parses real SvitloBot ON/OFF events and ignores schedule/weekly noise',
        () {
      final html = _buildTelegramPageHtml(
        beforePostId: 2269,
        messages: [
          (
            id: 2268,
            datetimeUtc: '2026-12-23T23:05:00+00:00',
            bodyHtml:
                '📊 Тижневий графік, 21.12 - 27.12 #week<br/>🔄 Це повідомлення оновлюється автоматично',
          ),
          (
            id: 2269,
            datetimeUtc: '2026-12-24T01:40:45+00:00',
            bodyHtml:
                '🔴 03:36 Світло зникло<br/>🕓 Воно було 2год 59хв<br/>🗓️ Очікуємо за розкладом о 08:30',
          ),
          (
            id: 2270,
            datetimeUtc: '2026-12-24T05:27:51+00:00',
            bodyHtml:
                '🟢 07:27 Світло з&#39;явилося<br/>🕓 Його не було 3год 51хв<br/>🗓️ Наступне планове: 14:00 - 19:00',
          ),
          (
            id: 2271,
            datetimeUtc: '2026-12-24T06:00:00+00:00',
            bodyHtml:
                'Відключення на чт, 24.12 (сьогодні):<br/>▪️ 14:00 - 19:00<br/>💡 19:00 - 24:00',
          ),
          (
            id: 2275,
            datetimeUtc: '2026-12-24T22:52:49+00:00',
            bodyHtml:
                '🔴 00:48 Світло зникло<br/>🕓 Воно було 4год 41хв<br/>🗓️ Очікуємо за розкладом о 04:30',
          ),
          (
            id: 2276,
            datetimeUtc: '2026-12-25T02:29:18+00:00',
            bodyHtml:
                '🟢 04:29 Світло з&#39;явилося<br/>🕓 Його не було 3год 40хв<br/>🗓️ Наступне планове: 10:30 - 16:00',
          ),
        ],
      );

      final page = TelegramPowerMonitorSource.parseChannelPage(
        html,
        expectedUsername: 'svitlobot_irpin',
      );

      expect(page.channelTitle, 'СвітлоБот ⚡ Ірпінь');
      expect(page.beforePostId, 2269);
      expect(page.minPostIdOnPage, 2268);
      expect(page.maxPostIdOnPage, 2276);
      expect(page.latestPausePostId, isNull);
      expect(page.events.length, 4);

      expect(page.events[0].firebaseKey, 'tg:svitlobot_irpin:2269');
      expect(page.events[0].status, 'offline');
      expect(page.events[0].timestamp, DateTime(2026, 12, 24, 3, 36));
      expect(page.events[0].device, TelegramPowerMonitorSource.deviceTag);

      expect(page.events[1].firebaseKey, 'tg:svitlobot_irpin:2270');
      expect(page.events[1].status, 'online');
      expect(page.events[1].timestamp, DateTime(2026, 12, 24, 7, 27));

      expect(page.events[2].firebaseKey, 'tg:svitlobot_irpin:2275');
      expect(page.events[2].status, 'offline');
      expect(page.events[2].timestamp, DateTime(2026, 12, 25, 0, 48));

      expect(page.events[3].firebaseKey, 'tg:svitlobot_irpin:2276');
      expect(page.events[3].status, 'online');
      expect(page.events[3].timestamp, DateTime(2026, 12, 25, 4, 29));
    });

    test('detects paused/deactivated SvitloBot channel', () {
      final html = _buildTelegramPageHtml(
        title: 'СвітлоБот Бровари',
        messages: [
          (
            id: 63,
            datetimeUtc: '2024-08-21T10:00:00+00:00',
            bodyHtml: '🟢 13:00 Світло з&#39;явилося',
          ),
          (
            id: 64,
            datetimeUtc: '2024-08-22T16:06:47+00:00',
            bodyHtml: '🚫 Систему Світлобот зупинено в цьому каналі',
          ),
          (
            id: 66,
            datetimeUtc: '2026-11-18T23:07:52+00:00',
            bodyHtml:
                'Даний канал більше 6 місяців неактивний.<br/>Система Світлобот видалена з каналу.',
          ),
        ],
      );

      final page = TelegramPowerMonitorSource.parseChannelPage(
        html,
        expectedUsername: 'svitlobot_brovary',
      );
      expect(page.events.length, 1);
      expect(page.latestPausePostId, 66);
    });

    test('throws notPublicOrNotFound for stub HTML of nonexistent/private page',
        () {
      expect(
        () => TelegramPowerMonitorSource.parseChannelPage(
          '<html><body><div class="tgme_page_extra">If you have Telegram...</div></body></html>',
          expectedUsername: 'nonexistent_chan',
        ),
        throwsA(
          isA<TelegramChannelException>().having(
            (e) => e.code,
            'code',
            TelegramChannelErrorCode.notPublicOrNotFound,
          ),
        ),
      );
    });

    test('ignores quoted reply text when a reply has only a photo/sticker', () {
      const html = '''
<!DOCTYPE html><html><body>
<div class="tgme_channel_info">
  <div class="tgme_channel_info_header_title">СвітлоБот ⚡ Тест</div>
</div>
<div class="tgme_widget_message" data-post="svitlobot_test/301">
  <a class="tgme_widget_message_reply">
    <div class="tgme_widget_message_text">🔴 03:36 Світло зникло</div>
  </a>
  <div class="tgme_widget_message_photo_wrap"></div>
  <a class="tgme_widget_message_date"><time datetime="2026-12-25T10:00:00+00:00"></time></a>
</div>
</body></html>''';

      final page = TelegramPowerMonitorSource.parseChannelPage(
        html,
        expectedUsername: 'svitlobot_test',
      );
      expect(page.events, isEmpty);
    });

    test('preserves deterministic postId order for two events in the same minute',
        () {
      final html = _buildTelegramPageHtml(
        messages: [
          (
            id: 2276,
            datetimeUtc: '2026-12-24T22:48:50+00:00',
            bodyHtml: '🟢 00:48 Світло з&#39;явилося',
          ),
          (
            id: 2275,
            datetimeUtc: '2026-12-24T22:48:10+00:00',
            bodyHtml: '🔴 00:48 Світло зникло',
          ),
        ],
      );

      final page = TelegramPowerMonitorSource.parseChannelPage(
        html,
        expectedUsername: 'svitlobot_irpin',
      );
      expect(page.events.length, 2);
      expect(page.events[0].firebaseKey, 'tg:svitlobot_irpin:2275');
      expect(page.events[0].status, 'offline');
      expect(page.events[1].firebaseKey, 'tg:svitlobot_irpin:2276');
      expect(page.events[1].status, 'online');
    });

    test('parses Ukrainian "об" preposition, dashes, and ignores unrelated admin notices',
        () {
      final html = _buildTelegramPageHtml(
        messages: [
          (
            id: 401,
            datetimeUtc: '2026-12-25T09:05:00+00:00',
            bodyHtml: '🔴 Світло зникло об 11:00',
          ),
          (
            id: 402,
            datetimeUtc: '2026-12-25T10:00:00+00:00',
            bodyHtml: 'Увага: технічна перерва на сайті водоканалу до 15:00',
          ),
          (
            id: 403,
            datetimeUtc: '2026-12-25T11:30:00+00:00',
            bodyHtml: '🟢 13:30 — Живлення відновлено',
          ),
        ],
      );

      final page = TelegramPowerMonitorSource.parseChannelPage(
        html,
        expectedUsername: 'svitlobot_irpin',
      );
      expect(page.events.length, 2);
      expect(page.events[0].status, 'offline');
      expect(page.events[0].timestamp, DateTime(2026, 12, 25, 11, 0));
      expect(page.events[1].status, 'online');
      expect(page.events[1].timestamp, DateTime(2026, 12, 25, 13, 30));
      expect(page.latestPausePostId, isNull);
    });
  });

  group('TelegramPowerMonitorSource HTTP caching, fallback, and pagination',
      () {
    test('uses ETag conditional GET (304 Not Modified) on subsequent polls',
        () async {
      var requests = 0;
      String? capturedIfNoneMatch;

      final client = MockClient((request) async {
        requests++;
        capturedIfNoneMatch = request.headers['If-None-Match'];
        if (requests == 1) {
          return http.Response(
            _buildTelegramPageHtml(
              messages: [
                (
                  id: 100,
                  datetimeUtc: '2026-12-25T02:29:18+00:00',
                  bodyHtml: '🟢 04:29 Світло з&#39;явилося',
                ),
              ],
            ),
            200,
            headers: {
              'content-type': 'text/html; charset=utf-8',
              'etag': '"tg-v1"',
            },
          );
        }
        return http.Response('', 304);
      });

      final source = TelegramPowerMonitorSource(
        client: client,
        pageDelay: Duration.zero,
      );

      final first = await source.fetchChannelEvents('svitlobot_irpin');
      expect(first.notModified, isFalse);
      expect(first.events.length, 1);

      final second = await source.fetchChannelEvents('svitlobot_irpin');
      expect(second.notModified, isTrue);
      expect(capturedIfNoneMatch, '"tg-v1"');
    });

    test('falls back from t.me to telegram.me on transient failure', () async {
      final visitedHosts = <String>[];
      final client = MockClient((request) async {
        visitedHosts.add(request.url.host);
        if (request.url.host == 't.me') {
          return http.Response('Service Unavailable', 503);
        }
        return http.Response(
          _buildTelegramPageHtml(
            messages: [
              (
                id: 500,
                datetimeUtc: '2026-12-25T02:29:18+00:00',
                bodyHtml: '🔴 04:25 Світло зникло',
              ),
            ],
          ),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final source = TelegramPowerMonitorSource(
        client: client,
        pageDelay: Duration.zero,
      );

      final res = await source.fetchChannelEvents('svitlobot_irpin');
      expect(visitedHosts, ['t.me', 'telegram.me']);
      expect(res.events.length, 1);
      expect(res.events.first.status, 'offline');
    });

    test('bridges gap via ?before=<id> when app was closed for several days',
        () async {
      final queriedCursors = <String?>[];
      final client = MockClient((request) async {
        final before = request.url.queryParameters['before'];
        queriedCursors.add(before);
        if (before == null) {
          return http.Response(
            _buildTelegramPageHtml(
              beforePostId: 210,
              messages: [
                (
                  id: 210,
                  datetimeUtc: '2026-12-25T02:29:18+00:00',
                  bodyHtml: '🟢 04:29 Світло з&#39;явилося',
                ),
              ],
            ),
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          );
        }
        return http.Response(
          _buildTelegramPageHtml(
            beforePostId: 200,
            messages: [
              (
                id: 205,
                datetimeUtc: '2026-12-24T22:52:49+00:00',
                bodyHtml: '🔴 00:48 Світло зникло',
              ),
              (
                id: 200,
                datetimeUtc: '2026-12-24T18:07:16+00:00',
                bodyHtml: '🟢 20:07 Світло з&#39;явилося',
              ),
            ],
          ),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final source = TelegramPowerMonitorSource(
        client: client,
        pageDelay: Duration.zero,
      );

      final res = await source.fetchChannelEvents(
        'svitlobot_irpin',
        fullBackfill: false,
        knownLatestPostId: 201,
      );

      expect(queriedCursors, [null, '210']);
      expect(res.events.length, 3);
      expect(res.windowMinPostId, 200);
    });

    test('decodes UTF-8 bytes safely even when Content-Type lacks charset',
        () async {
      final rawHtml = _buildTelegramPageHtml(
        messages: [
          (
            id: 700,
            datetimeUtc: '2026-12-25T02:29:18+00:00',
            bodyHtml: '🟢 04:29 Світло з&#39;явилося',
          ),
        ],
      );
      final client = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode(rawHtml),
          200,
          headers: {'content-type': 'text/html'}, // intentionally no charset
        );
      });

      final source = TelegramPowerMonitorSource(
        client: client,
        pageDelay: Duration.zero,
      );
      final res = await source.fetchChannelEvents('svitlobot_irpin');
      expect(res.events.length, 1);
      expect(res.events.first.status, 'online');
    });
  });

  group('PowerMonitorService Telegram state evaluation, lifecycle & DB sync',
      () {
    late Directory tempDir;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tempDir = Directory.systemTemp.createTempSync('lumen_tg_pm_test_');
      PathProviderPlatform.instance = _TestPathProviderPlatform(tempDir.path);
    });

    tearDownAll(() async {
      await HistoryService().close();
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await HistoryService().clearPowerEvents();
    });

    test('event-only evaluation keeps status fresh across multi-day uptime',
        () {
      final now = DateTime(2026, 12, 25, 12, 0);
      final snap = PowerMonitorService.evaluatePowerState(
        isEnabled: true,
        customUrl: null,
        source: PowerMonitorSource.telegramChannel,
        telegramChannel: 'svitlobot_irpin',
        rawStatus: 'online',
        lastEventTime: now.subtract(const Duration(days: 4)),
        lastSeen: null,
        ttl: const Duration(minutes: 5), // ignored for Telegram event-only
        now: now,
      );

      expect(snap.status, RealPowerState.online);
      expect(snap.reason, PowerStateReason.fresh);
    });

    test('marks channelPaused when SvitloBot stopped the channel', () {
      final now = DateTime(2026, 12, 25, 12, 0);
      final snap = PowerMonitorService.evaluatePowerState(
        isEnabled: true,
        customUrl: null,
        source: PowerMonitorSource.telegramChannel,
        telegramChannel: 'svitlobot_brovary',
        isChannelPaused: true,
        rawStatus: 'online',
        lastEventTime: now.subtract(const Duration(hours: 2)),
        now: now,
      );

      expect(snap.status, RealPowerState.unknown);
      expect(snap.reason, PowerStateReason.channelPaused);
    });

    test('marks staleEvent when Telegram channel has no events for >14 days',
        () {
      final now = DateTime(2026, 12, 25, 12, 0);
      final snap = PowerMonitorService.evaluatePowerState(
        isEnabled: true,
        customUrl: null,
        source: PowerMonitorSource.telegramChannel,
        telegramChannel: 'svitlobot_irpin',
        rawStatus: 'online',
        lastEventTime: now.subtract(const Duration(days: 15)),
        now: now,
      );

      expect(snap.status, RealPowerState.unknown);
      expect(snap.reason, PowerStateReason.staleEvent);
    });

    test(
        'reconciles owner-deleted false positives while preserving older archive and manual edits',
        () async {
      final service = PowerMonitorService();
      final db = await HistoryService().database;

      // Seed:
      // - post #90: older archived event outside scanned window [100..inf) -> MUST KEEP
      // - post #101: valid event inside window -> MUST KEEP
      // - post #102: false-positive deleted by channel owner -> MUST DELETE
      // - post #103: manually edited by user (is_manual=1) -> MUST KEEP
      for (final row in [
        PowerEvent(
          firebaseKey: 'tg:svitlobot_irpin:90',
          status: 'online',
          timestamp: DateTime(2026, 12, 10, 12, 0),
          device: TelegramPowerMonitorSource.deviceTag,
        ),
        PowerEvent(
          firebaseKey: 'tg:svitlobot_irpin:101',
          status: 'offline',
          timestamp: DateTime(2026, 12, 25, 0, 48),
          device: TelegramPowerMonitorSource.deviceTag,
        ),
        PowerEvent(
          firebaseKey: 'tg:svitlobot_irpin:102',
          status: 'online',
          timestamp: DateTime(2026, 12, 25, 1, 10),
          device: TelegramPowerMonitorSource.deviceTag,
        ),
        PowerEvent(
          firebaseKey: 'tg:svitlobot_irpin:103',
          status: 'offline',
          timestamp: DateTime(2026, 12, 25, 2, 0),
          device: 'manual',
          isManual: true,
        ),
      ]) {
        await db.insert('power_events', row.toMap());
      }

      // New Telegram fetch for window [100..inf): #102 was deleted, #104 appeared.
      final mutated = await service.reconcileTelegramEventsForTesting(
        TelegramChannelFetchResult(
          username: 'svitlobot_irpin',
          windowMinPostId: 100,
          reachedChannelStart: false,
          events: [
            PowerEvent(
              firebaseKey: 'tg:svitlobot_irpin:101',
              status: 'offline',
              timestamp: DateTime(2026, 12, 25, 0, 48),
              device: TelegramPowerMonitorSource.deviceTag,
            ),
            PowerEvent(
              firebaseKey: 'tg:svitlobot_irpin:104',
              status: 'online',
              timestamp: DateTime(2026, 12, 25, 4, 29),
              device: TelegramPowerMonitorSource.deviceTag,
            ),
          ],
        ),
      );

      expect(mutated, isTrue);

      final remaining = await service.getLocalEvents();
      final keys = remaining.map((e) => e.firebaseKey).toSet();
      expect(
        keys,
        {
          'tg:svitlobot_irpin:90',
          'tg:svitlobot_irpin:101',
          'tg:svitlobot_irpin:103',
          'tg:svitlobot_irpin:104',
        },
      );
      expect(keys.contains('tg:svitlobot_irpin:102'), isFalse);

      // Now simulate owner clearing the entire channel (reachedChannelStart=true, events=[]).
      final cleared = await service.reconcileTelegramEventsForTesting(
        const TelegramChannelFetchResult(
          username: 'svitlobot_irpin',
          windowMinPostId: null,
          reachedChannelStart: true,
          events: [],
        ),
      );
      expect(cleared, isTrue);

      final afterClear = await service.getLocalEvents();
      expect(afterClear.map((e) => e.firebaseKey).toList(),
          ['tg:svitlobot_irpin:103']); // only manual override remains
    });

    test(
        'SQLite range reconciliation does not treat underscore as wildcard or delete sibling channels',
        () async {
      final service = PowerMonitorService();
      final db = await HistoryService().database;

      await db.insert(
        'power_events',
        PowerEvent(
          firebaseKey: 'tg:svitlobotxirpin:500',
          status: 'online',
          timestamp: DateTime(2026, 12, 25, 4, 0),
          device: TelegramPowerMonitorSource.deviceTag,
        ).toMap(),
      );
      await db.insert(
        'power_events',
        PowerEvent(
          firebaseKey: 'tg:svitlobot_irpin:501',
          status: 'offline',
          timestamp: DateTime(2026, 12, 25, 5, 0),
          device: TelegramPowerMonitorSource.deviceTag,
        ).toMap(),
      );

      await service.reconcileTelegramEventsForTesting(
        const TelegramChannelFetchResult(
          username: 'svitlobot_irpin',
          windowMinPostId: null,
          reachedChannelStart: true,
          events: [],
        ),
      );

      final remaining = await service.getLocalEvents();
      expect(
        remaining.map((e) => e.firebaseKey).toList(),
        ['tg:svitlobotxirpin:500'],
      );
    });

    test(
        'testAndSetTelegramChannel reuses fetched payload without duplicate HTTP requests and restores staleness timer on resume',
        () async {
      var httpCalls = 0;
      final client = MockClient((request) async {
        httpCalls++;
        return http.Response.bytes(
          utf8.encode(
            _buildTelegramPageHtml(
              messages: [
                (
                  id: 901,
                  datetimeUtc: '2026-12-25T02:29:18+00:00',
                  bodyHtml: '🟢 04:29 Світло з&#39;явилося',
                ),
              ],
            ),
          ),
          200,
          headers: {'content-type': 'text/html; charset=utf-8'},
        );
      });

      final service = PowerMonitorService();
      service.setTelegramSourceForTesting(
        TelegramPowerMonitorSource(client: client, pageDelay: Duration.zero),
      );
      await service.setEnabled(true);

      final testRes = await service.testAndSetTelegramChannel('svitlobot_irpin');
      expect(testRes.success, isTrue);
      expect(testRes.fetchResult, isNotNull);
      expect(httpCalls, 1); // no duplicate fetch after testChannel!

      // Simulate Android background pause -> resume and verify staleness timer is restored.
      service.handleAppLifecycleState(
        AppLifecycleState.paused,
        foregroundOnlyOverride: true,
      );
      expect(service.isPollingActive, isFalse);
      expect(service.isStalenessTimerActive, isFalse);

      var notifiedOnResume = false;
      void listener() => notifiedOnResume = true;
      service.addEventsSyncedListener(listener);

      service.handleAppLifecycleState(
        AppLifecycleState.resumed,
        foregroundOnlyOverride: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(service.isAppInForeground, isTrue);
      expect(service.isStalenessTimerActive, isTrue);
      expect(notifiedOnResume, isTrue);

      service.removeEventsSyncedListener(listener);
      service.stopPolling();
    });

    test('pauses polling timers on Android background lifecycle transition',
        () {
      final service = PowerMonitorService();
      service.handleAppLifecycleState(
        AppLifecycleState.paused,
        foregroundOnlyOverride: true,
      );
      expect(service.isAppInForeground, isFalse);
      expect(service.isPollingActive, isFalse);

      service.handleAppLifecycleState(
        AppLifecycleState.resumed,
        foregroundOnlyOverride: true,
      );
      expect(service.isAppInForeground, isTrue);
    });

    test('background schedule refresh isolates syncPowerMonitor failures',
        () async {
      var called = false;
      final ok = await refreshBackgroundSchedules(
        applyPending: () async => true,
        fetchSchedules: () async => {},
        applySchedules: (_) async {},
        checkAddresses: () async {},
        syncPowerMonitor: () async {
          called = true;
          throw Exception('Simulated Telegram outage');
        },
      );
      expect(called, isTrue);
      // Empty schedules returns false, but syncPowerMonitor error must not throw.
      expect(ok, isFalse);
    });
  });
}
