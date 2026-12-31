import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors.dart';
import '../data/academic_calendar.dart' show schoolDate;
import '../data/edu_models.dart';
import '../data/room_suggestions.dart';
import 'edu_providers.dart';

/// Replacing the signed-in client also retires its cache and request queue.
final roomQueriesProvider = Provider((ref) {
  ref.watch(eduSessionProvider.select((s) => s.account?.username));
  return RoomQueries(ref.watch(eduClientProvider).ehall.freeRooms);
});

/// Serialize the *whole* operation, including the browser identity probes.
/// A date change can supersede a search, but must not overlap the active POST.
class RoomQueries {
  RoomQueries(this._fetch);
  final Future<List<FreeRoom>> Function(DateTime, int, int) _fetch;
  final _cache =
      <(DateTime, RoomBlock), ({DateTime at, List<FreeRoom> rooms})>{};
  Future<void> _tail = Future.value();

  Future<List<FreeRoom>?> _query(
    DateTime date,
    RoomBlock block, {
    required bool force,
    required bool Function() current,
  }) async {
    final previous = _tail;
    final turn = Completer<void>();
    _tail = turn.future;
    await previous;
    try {
      if (!current()) return null;
      final key = (date, block);
      final hit = _cache[key];
      if (!force &&
          hit != null &&
          DateTime.now().difference(hit.at) < const Duration(minutes: 15)) {
        return hit.rooms;
      }
      _cache.remove(key);
      for (var attempt = 0; ; attempt++) {
        try {
          final rooms = await _fetch(date, block.from, block.to);
          // Bound memory even when exploring many custom ranges.
          if (_cache.length >= 48) _cache.remove(_cache.keys.first);
          _cache[key] = (at: DateTime.now(), rooms: rooms);
          return rooms;
        } on AppError catch (e) {
          if (!current()) return null;
          final delay = switch (e.kind) {
            AppErrorKind.timeout ||
            AppErrorKind.serverError => const Duration(milliseconds: 800),
            AppErrorKind.campusNetwork when e.retryable => const Duration(
              milliseconds: 800,
            ),
            AppErrorKind.maintenanceOrThrottle => const Duration(seconds: 3),
            _ => null,
          };
          if (attempt != 0 || delay == null) rethrow;
          await Future<void>.delayed(delay);
          if (!current()) return null;
        }
      }
    } finally {
      turn.complete();
    }
  }
}

typedef RoomQuery = ({DateTime date, RoomBlock? exact});

final roomSearchProvider = StateNotifierProvider.autoDispose
    .family<RoomSearch, RoomResults, RoomQuery>((ref, query) {
      final client = ref.watch(roomQueriesProvider);
      final now = ref.read(clockProvider).value ?? DateTime.now();
      final cst = now.toUtc().add(const Duration(hours: 8));
      final priority = query.date == schoolDate(now)
          ? currentOrNextBlock(
              cst.hour * 60 + cst.minute,
              (i) => BellSeason.of(query.date).table[i - 1].end,
            )
          : null;
      return RoomSearch(client, query, priority);
    });

class RoomResults {
  RoomResults(this.blocks, {this.rooms = const {}, this.errors = const {}});

  final List<RoomBlock> blocks;
  final Map<RoomBlock, List<FreeRoom>> rooms;
  final Map<RoomBlock, AppError> errors;
  late final loading = blocks
      .where((b) => !rooms.containsKey(b) && !errors.containsKey(b))
      .toSet();

  bool get needsLogin => errors.values.any((e) => _authError(e.kind));
}

bool _authError(AppErrorKind kind) =>
    kind == AppErrorKind.sessionExpired ||
    kind == AppErrorKind.account ||
    kind == AppErrorKind.captcha;

class RoomSearch extends StateNotifier<RoomResults> {
  RoomSearch(this._client, this._query, this._priority)
    : super(RoomResults(_query.exact == null ? kRoomBlocks : [_query.exact!])) {
    unawaited(_load());
  }

  final RoomQueries _client;
  final RoomQuery _query;
  final RoomBlock? _priority;

  Future<void> refresh({bool failedOnly = false}) async {
    if (state.loading.isNotEmpty) return;
    state = RoomResults(
      state.blocks,
      rooms: failedOnly ? state.rooms : const {},
    );
    await _load(force: true);
  }

  Future<void> _load({bool force = false}) async {
    final pending = state.loading.toList();
    final priority = _priority;
    if (priority != null && pending.remove(priority)) {
      pending.insert(0, priority);
    }
    for (final block in pending) {
      if (!mounted) return;
      try {
        final rooms = await _client._query(
          _query.date,
          block,
          force: force,
          current: () => mounted,
        );
        if (!mounted || rooms == null) return;
        state = RoomResults(
          state.blocks,
          rooms: {...state.rooms, block: rooms},
          errors: state.errors,
        );
      } on AppError catch (e) {
        if (!mounted) return;
        // EMAP has already tried to recover an expired session. Don't launch
        // another silent login for each queued block or keep hitting a 429.
        final stop =
            _authError(e.kind) ||
            e.kind == AppErrorKind.maintenanceOrThrottle ||
            e.kind == AppErrorKind.certificate ||
            (e.kind == AppErrorKind.campusNetwork && state.rooms.isEmpty);
        state = RoomResults(
          state.blocks,
          rooms: state.rooms,
          errors: {
            ...state.errors,
            if (stop)
              for (final b in state.loading) b: e
            else
              block: e,
          },
        );
        if (stop) return;
      }
    }
  }
}
