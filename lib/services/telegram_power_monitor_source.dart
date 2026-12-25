import 'dart:async';
import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../models/power_event.dart';
import 'app_logger.dart';
import 'schedule_clock.dart';

/// Typed failure reasons for Telegram public channel validation and fetching.
enum TelegramChannelErrorCode {
  invalidFormat,
  privateChannel,
  notPublicOrNotFound,
  rateLimited,
  networkError,
}

class TelegramChannelException implements Exception {
  final TelegramChannelErrorCode code;
  final String message;
  final int? httpStatus;

  const TelegramChannelException(
    this.code,
    this.message, {
    this.httpStatus,
  });

  @override
  String toString() => 'TelegramChannelException($code): $message';
}

/// Parsed single page from `https://t.me/s/<username>`.
class TelegramChannelPageResult {
  final String username;
  final String? channelTitle;
  final List<PowerEvent> events;
  final int? minPostIdOnPage;
  final int? maxPostIdOnPage;
  final int? beforePostId;
  final int? latestPausePostId;
  final DateTime? latestPauseTime;
  final int totalMessagesOnPage;

  const TelegramChannelPageResult({
    required this.username,
    required this.events,
    this.channelTitle,
    this.minPostIdOnPage,
    this.maxPostIdOnPage,
    this.beforePostId,
    this.latestPausePostId,
    this.latestPauseTime,
    this.totalMessagesOnPage = 0,
  });

  bool get hasMorePages => beforePostId != null && beforePostId! > 1;
}

/// Complete fetch result (1 or more pages) ready for SQLite reconciliation.
class TelegramChannelFetchResult {
  final String username;
  final String? channelTitle;
  final List<PowerEvent> events;
  final bool notModified;
  final bool isChannelPaused;
  final DateTime? pausedAt;

  /// Lowest numeric Telegram post ID observed across all fetched pages.
  /// Any stored non-manual event for this channel with `postId >= windowMinPostId`
  /// that is absent from [events] was deleted by the channel owner and should
  /// be removed from the local database.
  final int? windowMinPostId;

  /// True when pagination reached the very beginning of the public channel
  /// (or the channel currently has zero posts), allowing full cleanup of
  /// stale non-manual rows for this channel.
  final bool reachedChannelStart;

  const TelegramChannelFetchResult({
    required this.username,
    required this.events,
    this.channelTitle,
    this.notModified = false,
    this.isChannelPaused = false,
    this.pausedAt,
    this.windowMinPostId,
    this.reachedChannelStart = false,
  });
}

/// Verification result returned to UI when testing/saving a channel.
class TelegramChannelTestResult {
  final bool success;
  final String? normalizedUsername;
  final String? channelTitle;
  final int eventsFound;
  final PowerEvent? latestEvent;
  final bool isChannelPaused;
  final String? errorMessage;
  final TelegramChannelErrorCode? errorCode;

  /// Pre-fetched events from verification so saving the channel does not need
  /// to repeat the same HTTP requests immediately.
  final TelegramChannelFetchResult? fetchResult;

  const TelegramChannelTestResult({
    required this.success,
    this.normalizedUsername,
    this.channelTitle,
    this.eventsFound = 0,
    this.latestEvent,
    this.isChannelPaused = false,
    this.errorMessage,
    this.errorCode,
    this.fetchResult,
  });
}

/// Fetches and parses public SvitloBot Telegram channels via `https://t.me/s/<username>`.
///
/// Design goals:
/// - Pure HTTP + HTML5 DOM parsing (zero WebView, zero Telegram auth/API keys).
/// - Conditional GET (`ETag` / `If-None-Match`) for minimal bandwidth on steady polls.
/// - Mirror host fallback (`t.me` -> `telegram.me`) on transient network errors.
/// - Accurate Kyiv wall-clock event time resolution with midnight rollover handling.
/// - Strict filtering of non-power posts (planned schedules, `#week` charts, admin chatter).
/// - Detection of stopped/deactivated SvitloBot channels.
class TelegramPowerMonitorSource {
  static const String deviceTag = 'telegram_svitlobot';
  static const String keyPrefix = 'tg:';
  static const int maxBackfillPages = 5;
  static const int maxGapPages = 4;
  static const int maxEventsLimit = 200;
  static const Duration maxBackfillAge = Duration(days: 30);
  static const Duration requestTimeout = Duration(seconds: 12);

  static const List<String> _mirrorHosts = [
    't.me',
    'telegram.me',
  ];

  static const Map<String, String> _baseHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'uk-UA,uk;q=0.9,en-US;q=0.5',
  };

  static final RegExp _validUsernameRegex =
      RegExp(r'^[A-Za-z][A-Za-z0-9_]{3,30}[A-Za-z0-9]$');

  static final RegExp _offlineTimeFirstRegex = RegExp(
    r'(?<!\d)(\d{1,2}):(\d{2})(?:\s*[-–—:]\s*|\s+)(?:світло\s+зникло|світла\s+нема[єе]?|електроенергі[яї]\s+зникл[ао]|живлення\s+зникло|свет\s+пропал|света\s+нет)(?![а-яіїєґa-z0-9])',
    caseSensitive: false,
    unicode: true,
  );

  static final RegExp _offlineTextFirstRegex = RegExp(
    r'(?:світло\s+зникло|світла\s+нема[єе]?|електроенергі[яї]\s+зникл[ао]|живлення\s+зникло|свет\s+пропал|света\s+нет)(?:\s*(?:[-–—:]|об|[ов]))?\s+(\d{1,2}):(\d{2})(?!\d)',
    caseSensitive: false,
    unicode: true,
  );

  static final RegExp _onlineTimeFirstRegex = RegExp(
    r"(?<!\d)(\d{1,2}):(\d{2})(?:\s*[-–—:]\s*|\s+)(?:світло\s+з['’ʼ]?явилос[яь]?|світло\s+є|електроенергі[яї]\s+з['’ʼ]?явил[ао]с[яь]?|живлення\s+відновлено|свет\s+появился|свет\s+есть)(?![а-яіїєґa-z0-9])",
    caseSensitive: false,
    unicode: true,
  );

  static final RegExp _onlineTextFirstRegex = RegExp(
    r"(?:світло\s+з['’ʼ]?явилос[яь]?|світло\s+є|електроенергі[яї]\s+з['’ʼ]?явил[ао]с[яь]?|живлення\s+відновлено|свет\s+появился|свет\s+есть)(?:\s*(?:[-–—:]|об|[ов]))?\s+(\d{1,2}):(\d{2})(?!\d)",
    caseSensitive: false,
    unicode: true,
  );

  static final RegExp _scheduleOrChartNoiseRegex = RegExp(
    r'(?:#week|тижнев[иаій]+\s+графік|графік\s+відключень\s+за|відключення\s+на\s+|розклад\s+відключень|очікуємо\s+за\s+розкладом|наступне\s+планове)',
    caseSensitive: false,
    unicode: true,
  );

  static final RegExp _channelPausedRegex = RegExp(
    r'(?:систему\s+світлобот\s+зупинено|систему\s+деактивовано|система\s+світлобот\s+видалена|моніторинг\s+зупинено|(?:світлобот|канал|моніторинг|систему?).{0,32}технічн[аоїу]+\s+перерв[аиу]|технічн[аоїу]+\s+перерв[аиу]\s+(?:у\s+роботі\s+)?(?:світлобот|моніторинг|канал))',
    caseSensitive: false,
    unicode: true,
  );

  final http.Client? _injectedClient;
  final Duration _pageDelay;
  final Map<String, String> _etagByChannel = {};
  final Map<String, String> _lastModifiedByChannel = {};

  TelegramPowerMonitorSource({
    http.Client? client,
    Duration pageDelay = const Duration(milliseconds: 220),
  })  : _injectedClient = client,
        _pageDelay = pageDelay;

  /// Builds the canonical `firebase_key` value stored in SQLite `power_events`.
  static String buildEventKey(String username, int postId) =>
      '$keyPrefix${username.toLowerCase()}:$postId';

  /// Extracts numeric `postId` from a stored `tg:<channel>:<postId>` key.
  static int? extractPostIdFromKey(String key, String username) {
    final prefix = '$keyPrefix${username.toLowerCase()}:';
    if (!key.toLowerCase().startsWith(prefix)) return null;
    return int.tryParse(key.substring(prefix.length));
  }

  /// Normalizes user input (`@channel`, `channel`, `https://t.me/channel`,
  /// `https://t.me/s/channel`, `https://telegram.me/channel/123`) into a bare
  /// public Telegram channel username.
  ///
  /// Throws [TelegramChannelException] with a user-friendly Ukrainian message
  /// on private invite links or malformed values.
  static String normalizeChannelUsername(String rawInput) {
    var value = rawInput.trim();
    if (value.isEmpty) {
      throw const TelegramChannelException(
        TelegramChannelErrorCode.invalidFormat,
        'Введіть посилання або @username публічного Telegram-каналу.',
      );
    }

    // Strip leading @ if present
    if (value.startsWith('@')) {
      value = value.substring(1).trim();
    }

    // Detect invite links before URL parsing
    if (value.startsWith('+') ||
        value.contains('/+') ||
        value.toLowerCase().contains('joinchat/')) {
      throw const TelegramChannelException(
        TelegramChannelErrorCode.privateChannel,
        'Приватні канали (посилання з «+» або joinchat) не підтримуються. '
        'Канал СвітлоБота має бути публічним (наприклад, @svitlobot_...).',
      );
    }

    // Parse full or scheme-less Telegram URLs
    if (value.contains('://') ||
        value.toLowerCase().startsWith('t.me/') ||
        value.toLowerCase().startsWith('telegram.me/') ||
        value.toLowerCase().startsWith('telegram.dog/')) {
      final withScheme = value.contains('://') ? value : 'https://$value';
      final uri = Uri.tryParse(withScheme);
      if (uri == null) {
        throw const TelegramChannelException(
          TelegramChannelErrorCode.invalidFormat,
          'Некоректне посилання на Telegram-канал.',
        );
      }
      final host = uri.host.toLowerCase();
      if (host != 't.me' &&
          host != 'www.t.me' &&
          host != 'telegram.me' &&
          host != 'www.telegram.me' &&
          host != 'telegram.dog') {
        throw const TelegramChannelException(
          TelegramChannelErrorCode.invalidFormat,
          'Посилання має вести на t.me або telegram.me.',
        );
      }

      final segments =
          uri.pathSegments.where((s) => s.trim().isNotEmpty).toList();
      if (segments.isEmpty) {
        throw const TelegramChannelException(
          TelegramChannelErrorCode.invalidFormat,
          'У посиланні відсутня назва каналу.',
        );
      }

      var first = segments[0];
      if (first.startsWith('+') ||
          first.toLowerCase() == 'joinchat' ||
          (first.toLowerCase() == 'c' &&
              segments.length >= 2 &&
              RegExp(r'^\d+$').hasMatch(segments[1]))) {
        throw const TelegramChannelException(
          TelegramChannelErrorCode.privateChannel,
          'Приватні канали (посилання з «+», joinchat або t.me/c/...) не підтримуються. '
          'Оберіть публічний канал (наприклад, t.me/svitlobot_...).',
        );
      }
      if (first.toLowerCase() == 's') {
        if (segments.length < 2) {
          throw const TelegramChannelException(
            TelegramChannelErrorCode.invalidFormat,
            'У посиланні t.me/s/ відсутня назва каналу.',
          );
        }
        first = segments[1];
      }
      value = first;
    }

    // Strip accidental query/fragment/trailing slashes
    value = value.split('?').first.split('#').first.replaceAll('/', '').trim();

    if (!_validUsernameRegex.hasMatch(value)) {
      throw const TelegramChannelException(
        TelegramChannelErrorCode.invalidFormat,
        'Некоректний username каналу. Дозволені лише латинські літери, '
        'цифри та «_» (від 5 до 32 символів, наприклад: svitlobot_irpin).',
      );
    }

    return value;
  }

  /// Resolves the exact Kyiv wall-clock [DateTime] of a SvitloBot event using
  /// the message publication UTC timestamp and the `HH:MM` printed in the text.
  ///
  /// Handles both UTC-to-Kyiv date shifts (e.g. 22:52 UTC -> 00:52 Kyiv next day)
  /// and midnight rollover (e.g. power lost at 23:57 Kyiv, posted at 00:02 Kyiv).
  static DateTime resolveEventTimestamp({
    required DateTime postUtcTime,
    required int eventHour,
    required int eventMinute,
  }) {
    final postKyiv = ScheduleClock.from(postUtcTime.toUtc());
    var candidate = DateTime(
      postKyiv.year,
      postKyiv.month,
      postKyiv.day,
      eventHour,
      eventMinute,
    );
    final postWall = DateTime(
      postKyiv.year,
      postKyiv.month,
      postKyiv.day,
      postKyiv.hour,
      postKyiv.minute,
      postKyiv.second,
    );

    final diff = candidate.difference(postWall);
    if (diff > const Duration(hours: 12)) {
      // Event occurred shortly before midnight; post arrived after midnight.
      candidate = DateTime(
        postKyiv.year,
        postKyiv.month,
        postKyiv.day - 1,
        eventHour,
        eventMinute,
      );
    } else if (diff < -const Duration(hours: 12)) {
      // Rare clock skew across midnight in the opposite direction.
      candidate = DateTime(
        postKyiv.year,
        postKyiv.month,
        postKyiv.day + 1,
        eventHour,
        eventMinute,
      );
    }

    return candidate;
  }

  /// Parses raw HTML returned by `https://t.me/s/<username>`.
  static TelegramChannelPageResult parseChannelPage(
    String html, {
    required String expectedUsername,
  }) {
    final document = html_parser.parse(html);
    final titleElement =
        document.querySelector('.tgme_channel_info_header_title');
    final channelTitle = titleElement?.text.trim();
    final messageElements =
        document.querySelectorAll('.tgme_widget_message[data-post]');

    // Non-existent or private channels render a bare stub without channel info
    // and without any widget message elements.
    if (titleElement == null && messageElements.isEmpty) {
      throw const TelegramChannelException(
        TelegramChannelErrorCode.notPublicOrNotFound,
        'Канал не знайдено або він є приватним / закритим для веб-перегляду.',
      );
    }

    final events = <PowerEvent>[];
    int? minPostId;
    int? maxPostId;
    int? latestPausePostId;
    DateTime? latestPauseTime;

    for (final msgEl in messageElements) {
      final dataPost = msgEl.attributes['data-post'] ?? '';
      final slashIdx = dataPost.lastIndexOf('/');
      if (slashIdx == -1 || slashIdx == dataPost.length - 1) continue;
      final postId = int.tryParse(dataPost.substring(slashIdx + 1));
      if (postId == null) continue;

      if (minPostId == null || postId < minPostId) minPostId = postId;
      if (maxPostId == null || postId > maxPostId) maxPostId = postId;

      final timeEl =
          msgEl.querySelector('.tgme_widget_message_date time[datetime]') ??
              msgEl.querySelector('time[datetime]');
      final datetimeAttr = timeEl?.attributes['datetime'];
      final postUtc =
          datetimeAttr != null ? DateTime.tryParse(datetimeAttr) : null;
      if (postUtc == null) continue;

      final textEl = _findMainMessageText(msgEl);
      if (textEl == null) continue;
      final rawText = _extractMultilineText(textEl);
      if (rawText.isEmpty) continue;

      final parsed = _classifyMessage(
        text: rawText,
        postUtc: postUtc,
        username: expectedUsername,
        postId: postId,
      );

      if (parsed.event != null) {
        events.add(parsed.event!);
      } else if (parsed.isPauseNotice) {
        if (latestPausePostId == null || postId > latestPausePostId) {
          latestPausePostId = postId;
          final postKyiv = ScheduleClock.from(postUtc.toUtc());
          latestPauseTime = DateTime(
            postKyiv.year,
            postKyiv.month,
            postKyiv.day,
            postKyiv.hour,
            postKyiv.minute,
            postKyiv.second,
          );
        }
      }
    }

    _sortEventsDeterministically(events, expectedUsername);

    int? beforePostId;
    final moreLink =
        document.querySelector('a.tme_messages_more[data-before]');
    if (moreLink != null) {
      beforePostId = int.tryParse(moreLink.attributes['data-before'] ?? '');
    }

    return TelegramChannelPageResult(
      username: expectedUsername,
      channelTitle: (channelTitle != null && channelTitle.isNotEmpty)
          ? channelTitle
          : null,
      events: events,
      minPostIdOnPage: minPostId,
      maxPostIdOnPage: maxPostId,
      beforePostId: beforePostId,
      latestPausePostId: latestPausePostId,
      latestPauseTime: latestPauseTime,
      totalMessagesOnPage: messageElements.length,
    );
  }

  /// Locates the message's own text element, strictly ignoring quoted reply
  /// blocks (`.tgme_widget_message_reply`) so photo/sticker replies to an old
  /// SvitloBot message never create duplicate power events.
  static dom.Element? _findMainMessageText(dom.Element msgEl) {
    bool isInsideReply(dom.Element el) {
      dom.Element? cur = el.parent;
      while (cur != null && !identical(cur, msgEl)) {
        if (cur.classes.contains('tgme_widget_message_reply')) {
          return true;
        }
        cur = cur.parent;
      }
      return false;
    }

    final candidates = msgEl.querySelectorAll('.tgme_widget_message_text');
    dom.Element? fallback;
    for (final el in candidates) {
      if (isInsideReply(el)) continue;
      if (el.classes.contains('js-message_text')) {
        return el;
      }
      fallback ??= el;
    }
    return fallback;
  }

  /// Deterministic ordering by (timestamp, postId) so two transitions within
  /// the same `HH:MM` minute always keep their exact chronological post order.
  static void _sortEventsDeterministically(
      List<PowerEvent> events, String username) {
    events.sort((a, b) {
      final tsCmp = a.timestamp.compareTo(b.timestamp);
      if (tsCmp != 0) return tsCmp;
      final pidA = extractPostIdFromKey(a.firebaseKey, username) ?? 0;
      final pidB = extractPostIdFromKey(b.firebaseKey, username) ?? 0;
      return pidA.compareTo(pidB);
    });
  }

  static String _extractMultilineText(dom.Element element) {
    final buffer = StringBuffer();
    void visit(dom.Node node) {
      if (node is dom.Text) {
        buffer.write(node.text);
      } else if (node is dom.Element) {
        final tag = node.localName?.toLowerCase();
        if (tag == 'br') {
          buffer.write('\n');
          return;
        }
        for (final child in node.nodes) {
          visit(child);
        }
        if (tag == 'p' || tag == 'div' || tag == 'li') {
          buffer.write('\n');
        }
      }
    }

    visit(element);
    return buffer
        .toString()
        .replaceAll('\r\n', '\n')
        .replaceAll('\u00A0', ' ')
        .trim();
  }

  static ({PowerEvent? event, bool isPauseNotice}) _classifyMessage({
    required String text,
    required DateTime postUtc,
    required String username,
    required int postId,
  }) {
    final normalizedFull = text.replaceAll(RegExp(r"[’ʼ`ʹ′]"), "'");
    final lines = normalizedFull
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return (event: null, isPauseNotice: false);

    // Check first line strictly for power transitions so body lines like
    // "🗓️ Очікуємо за розкладом о 21:00" or planned schedule posts never false-match.
    final firstLine = lines.first;

    if (!_scheduleOrChartNoiseRegex.hasMatch(firstLine)) {
      final offlineMatch = _offlineTimeFirstRegex.firstMatch(firstLine) ??
          _offlineTextFirstRegex.firstMatch(firstLine);
      if (offlineMatch != null) {
        final hour = int.tryParse(offlineMatch.group(1) ?? '');
        final minute = int.tryParse(offlineMatch.group(2) ?? '');
        if (hour != null &&
            minute != null &&
            hour >= 0 &&
            hour <= 23 &&
            minute >= 0 &&
            minute <= 59) {
          final ts = resolveEventTimestamp(
            postUtcTime: postUtc,
            eventHour: hour,
            eventMinute: minute,
          );
          return (
            event: PowerEvent(
              firebaseKey: buildEventKey(username, postId),
              status: 'offline',
              timestamp: ts,
              device: deviceTag,
              isManual: false,
            ),
            isPauseNotice: false,
          );
        }
      }

      final onlineMatch = _onlineTimeFirstRegex.firstMatch(firstLine) ??
          _onlineTextFirstRegex.firstMatch(firstLine);
      if (onlineMatch != null) {
        final hour = int.tryParse(onlineMatch.group(1) ?? '');
        final minute = int.tryParse(onlineMatch.group(2) ?? '');
        if (hour != null &&
            minute != null &&
            hour >= 0 &&
            hour <= 23 &&
            minute >= 0 &&
            minute <= 59) {
          final ts = resolveEventTimestamp(
            postUtcTime: postUtc,
            eventHour: hour,
            eventMinute: minute,
          );
          return (
            event: PowerEvent(
              firebaseKey: buildEventKey(username, postId),
              status: 'online',
              timestamp: ts,
              device: deviceTag,
              isManual: false,
            ),
            isPauseNotice: false,
          );
        }
      }
    }

    if (_channelPausedRegex.hasMatch(normalizedFull)) {
      return (event: null, isPauseNotice: true);
    }

    return (event: null, isPauseNotice: false);
  }

  /// Clears in-memory conditional cache (e.g. on manual pull-to-refresh or channel change).
  void clearConditionalCache([String? username]) {
    if (username == null) {
      _etagByChannel.clear();
      _lastModifiedByChannel.clear();
    } else {
      final key = username.toLowerCase();
      _etagByChannel.remove(key);
      _lastModifiedByChannel.remove(key);
    }
  }

  /// Fetches channel events with automatic gap-closing and optional backfill pagination.
  ///
  /// - When [fullBackfill] is false (routine foreground/background poll):
  ///   Fetches page 1 (with `If-None-Match` conditional caching). If [knownLatestPostId]
  ///   is set and page 1's oldest post is still newer than [knownLatestPostId],
  ///   walks backward up to [maxGapPages] pages to avoid history gaps.
  /// - When [fullBackfill] is true (initial connect / pull-to-refresh):
  ///   Bypasses conditional cache and fetches up to [maxBackfillPages] pages
  ///   (bounded by [maxBackfillAge] and [maxEventsLimit]).
  Future<TelegramChannelFetchResult> fetchChannelEvents(
    String rawChannel, {
    bool fullBackfill = false,
    int? knownLatestPostId,
    int? maxPagesOverride,
    Duration? requestTimeoutOverride,
    DateTime? now,
  }) async {
    final username = normalizeChannelUsername(rawChannel);
    final cacheKey = username.toLowerCase();
    final currentTime = now ?? DateTime.now();
    final cutoffTime = currentTime.subtract(maxBackfillAge);
    final effectiveTimeout = requestTimeoutOverride ?? requestTimeout;

    if (fullBackfill) {
      clearConditionalCache(username);
    }

    final client = _injectedClient ?? http.Client();
    final ownsClient = _injectedClient == null;

    try {
      final firstPageResp = await _fetchPageWithFallback(
        username,
        client: client,
        timeout: effectiveTimeout,
        useConditionalHeaders: !fullBackfill,
      );

      if (firstPageResp.notModified) {
        return TelegramChannelFetchResult(
          username: username,
          events: const [],
          notModified: true,
        );
      }

      final firstPage = parseChannelPage(
        firstPageResp.body!,
        expectedUsername: username,
      );

      final eventsByKey = <String, PowerEvent>{
        for (final e in firstPage.events) e.firebaseKey: e,
      };
      int? windowMinPostId = firstPage.minPostIdOnPage;
      int? latestPausePostId = firstPage.latestPausePostId;
      DateTime? latestPauseTime = firstPage.latestPauseTime;
      int? nextBefore = firstPage.beforePostId;
      var reachedStart = !firstPage.hasMorePages;

      final int maxExtraPages;
      if (maxPagesOverride != null) {
        maxExtraPages = (maxPagesOverride - 1).clamp(0, 10);
      } else if (fullBackfill) {
        maxExtraPages = maxBackfillPages - 1;
      } else {
        maxExtraPages = maxGapPages - 1;
      }

      bool needsMorePages() {
        if (nextBefore == null || nextBefore <= 1) return false;
        if (eventsByKey.length >= maxEventsLimit) return false;

        if (fullBackfill) {
          final oldestEvent = _oldestTimestamp(eventsByKey.values);
          if (oldestEvent != null && oldestEvent.isBefore(cutoffTime)) {
            return false;
          }
          return true;
        }

        // Routine sync: only walk further back if there's an unbridged gap since
        // the last known stored Telegram post ID.
        if (knownLatestPostId != null &&
            windowMinPostId != null &&
            windowMinPostId > knownLatestPostId) {
          return true;
        }

        // If page 1 contained only schedule/weekly/admin posts (zero power events)
        // and we have no local state yet, fetch 1 extra page to find the latest status.
        if (knownLatestPostId == null &&
            eventsByKey.isEmpty &&
            latestPausePostId == null) {
          return true;
        }

        return false;
      }

      var fetchedExtra = 0;
      while (fetchedExtra < maxExtraPages && needsMorePages()) {
        final cursor = nextBefore!;
        if (_pageDelay > Duration.zero) {
          await Future<void>.delayed(_pageDelay);
        }

        try {
          final pageResp = await _fetchPageWithFallback(
            username,
            client: client,
            timeout: effectiveTimeout,
            beforePostId: cursor,
            useConditionalHeaders: false,
          );
          if (pageResp.body == null) break;

          final page = parseChannelPage(
            pageResp.body!,
            expectedUsername: username,
          );

          // Guard against infinite loops if Telegram repeats the same cursor.
          if (page.minPostIdOnPage != null &&
              windowMinPostId != null &&
              page.minPostIdOnPage! >= windowMinPostId) {
            break;
          }

          for (final e in page.events) {
            eventsByKey.putIfAbsent(e.firebaseKey, () => e);
          }
          if (page.minPostIdOnPage != null) {
            windowMinPostId = windowMinPostId == null
                ? page.minPostIdOnPage
                : (page.minPostIdOnPage! < windowMinPostId
                    ? page.minPostIdOnPage
                    : windowMinPostId);
          }
          if (page.latestPausePostId != null &&
              (latestPausePostId == null ||
                  page.latestPausePostId! > latestPausePostId)) {
            latestPausePostId = page.latestPausePostId;
            latestPauseTime = page.latestPauseTime;
          }

          if (!page.hasMorePages || page.beforePostId == cursor) {
            reachedStart = !page.hasMorePages;
            nextBefore = null;
            break;
          }
          nextBefore = page.beforePostId;
          fetchedExtra++;
        } catch (e) {
          // Partial pagination error should never discard already-fetched page 1 data.
          AppLogger.w(
            'Telegram backfill stopped early on page ${fetchedExtra + 2} for @$cacheKey: $e',
            tag: 'PowerMonitor',
          );
          break;
        }
      }

      final sortedEvents = eventsByKey.values.toList();
      _sortEventsDeterministically(sortedEvents, username);

      int? latestPowerPostId;
      for (final e in sortedEvents) {
        final pid = extractPostIdFromKey(e.firebaseKey, username);
        if (pid != null &&
            (latestPowerPostId == null || pid > latestPowerPostId)) {
          latestPowerPostId = pid;
        }
      }

      final isChannelPaused = latestPausePostId != null &&
          (latestPowerPostId == null || latestPausePostId > latestPowerPostId);

      return TelegramChannelFetchResult(
        username: username,
        channelTitle: firstPage.channelTitle,
        events: sortedEvents,
        notModified: false,
        isChannelPaused: isChannelPaused,
        pausedAt: isChannelPaused ? latestPauseTime : null,
        windowMinPostId: windowMinPostId,
        reachedChannelStart: reachedStart,
      );
    } finally {
      if (ownsClient) client.close();
    }
  }

  /// Validates and tests a user-supplied channel before saving it, returning
  /// the already-fetched backfill payload so saving avoids duplicate requests.
  Future<TelegramChannelTestResult> testChannel(
    String rawChannel, {
    int? maxPagesOverride,
  }) async {
    try {
      final result = await fetchChannelEvents(
        rawChannel,
        fullBackfill: true,
        maxPagesOverride: maxPagesOverride ?? maxBackfillPages,
      );
      if (result.events.isEmpty && !result.isChannelPaused) {
        return TelegramChannelTestResult(
          success: false,
          normalizedUsername: result.username,
          channelTitle: result.channelTitle,
          eventsFound: 0,
          errorCode: TelegramChannelErrorCode.notPublicOrNotFound,
          errorMessage:
              'Канал «${result.channelTitle ?? '@${result.username}'}» знайдено, '
              'але в останніх повідомленнях немає подій СвітлоБота («Світло зникло» / «Світло з\'явилося»).',
        );
      }

      return TelegramChannelTestResult(
        success: true,
        normalizedUsername: result.username,
        channelTitle: result.channelTitle,
        eventsFound: result.events.length,
        latestEvent: result.events.isNotEmpty ? result.events.last : null,
        isChannelPaused: result.isChannelPaused,
        fetchResult: result,
      );
    } on TelegramChannelException catch (e) {
      return TelegramChannelTestResult(
        success: false,
        errorCode: e.code,
        errorMessage: e.message,
      );
    } catch (e) {
      return TelegramChannelTestResult(
        success: false,
        errorCode: TelegramChannelErrorCode.networkError,
        errorMessage: 'Не вдалося підключитися до Telegram: $e',
      );
    }
  }

  static DateTime? _oldestTimestamp(Iterable<PowerEvent> events) {
    DateTime? oldest;
    for (final e in events) {
      if (oldest == null || e.timestamp.isBefore(oldest)) {
        oldest = e.timestamp;
      }
    }
    return oldest;
  }

  Future<({bool notModified, String? body})> _fetchPageWithFallback(
    String username, {
    required http.Client client,
    required Duration timeout,
    int? beforePostId,
    required bool useConditionalHeaders,
  }) async {
    final cacheKey = username.toLowerCase();

    Object? lastError;
    for (var i = 0; i < _mirrorHosts.length; i++) {
      final host = _mirrorHosts[i];
      final uri = Uri.https(
        host,
        '/s/$username',
        beforePostId != null ? {'before': beforePostId.toString()} : null,
      );

      final headers = Map<String, String>.from(_baseHeaders);
      if (useConditionalHeaders && beforePostId == null && i == 0) {
        final etag = _etagByChannel[cacheKey];
        final lastMod = _lastModifiedByChannel[cacheKey];
        if (etag != null) headers['If-None-Match'] = etag;
        if (lastMod != null) headers['If-Modified-Since'] = lastMod;
      }

      try {
        final response =
            await client.get(uri, headers: headers).timeout(timeout);

        if (response.statusCode == 304) {
          return (notModified: true, body: null);
        }
        if (response.statusCode == 429) {
          throw const TelegramChannelException(
            TelegramChannelErrorCode.rateLimited,
            'Telegram тимчасово обмежив частоту запитів (HTTP 429). Спробуйте пізніше.',
            httpStatus: 429,
          );
        }
        if (response.statusCode == 404) {
          throw const TelegramChannelException(
            TelegramChannelErrorCode.notPublicOrNotFound,
            'Канал не знайдено або він є приватним.',
            httpStatus: 404,
          );
        }
        if (response.statusCode != 200) {
          throw TelegramChannelException(
            TelegramChannelErrorCode.networkError,
            'Помилка завантаження Telegram (HTTP ${response.statusCode}).',
            httpStatus: response.statusCode,
          );
        }

        if (beforePostId == null) {
          final etag = response.headers['etag'];
          final lastMod = response.headers['last-modified'];
          if (etag != null && etag.isNotEmpty) {
            _etagByChannel[cacheKey] = etag;
          }
          if (lastMod != null && lastMod.isNotEmpty) {
            _lastModifiedByChannel[cacheKey] = lastMod;
          }
        }

        // Always decode raw bytes as UTF-8 so a missing charset header on a
        // proxy/mirror never corrupts Cyrillic into Latin-1 and causes false pruning.
        final decodedBody = utf8.decode(response.bodyBytes, allowMalformed: true);
        return (notModified: false, body: decodedBody);
      } on TelegramChannelException catch (e) {
        if (e.code == TelegramChannelErrorCode.rateLimited ||
            e.code == TelegramChannelErrorCode.notPublicOrNotFound) {
          rethrow;
        }
        lastError = e;
      } catch (e) {
        lastError = e;
      }
    }

    if (lastError is TelegramChannelException) throw lastError;
    throw TelegramChannelException(
      TelegramChannelErrorCode.networkError,
      'Не вдалося завантажити сторінку Telegram: $lastError',
    );
  }
}
