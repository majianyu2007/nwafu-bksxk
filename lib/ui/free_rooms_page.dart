/// 空教室: the school's 空闲教室查询, organised around the student's day.
///
/// The five-block overview supports intersections and timetable suggestions.
/// A single period or custom range uses the school's exact start/end fields:
/// absence from a larger block tells us nothing about a shorter interval.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/edu_providers.dart';
import '../app/room_providers.dart';
import '../data/academic_calendar.dart' show schoolDate;
import '../data/edu_models.dart';
import '../data/room_suggestions.dart';
import '../data/timetable_logic.dart';
import 'edu_login_page.dart';
import 'layout.dart';
import 'widgets.dart';
import 'widgets/glass.dart';

class FreeRoomsPage extends ConsumerStatefulWidget {
  const FreeRoomsPage({super.key});

  @override
  ConsumerState<FreeRoomsPage> createState() => _FreeRoomsPageState();
}

class _FreeRoomsPageState extends ConsumerState<FreeRoomsPage> {
  late DateTime _date;

  /// Blocks a room must be free in to be listed (empty = any).
  final _need = <RoomBlock>{};
  RoomBlock? _exact;
  String? _building;
  String? _campus;
  bool _studyOnly = true;
  bool _longStreakOnly = false;
  final _search = TextEditingController();
  final _open = <String>{};
  RoomQuery get _query => (date: _date, exact: _exact);

  Map<RoomBlock, List<FreeRoom>> _rooms = const {};
  final _allRooms = <RoomId, FreeRoom>{};
  final _freeBlocksByRoom = <RoomId, Set<RoomBlock>>{};
  final _freeIdsByBlock = <RoomBlock, Set<RoomId>>{};
  final _campuses = <String>{};
  RoomDirectory? _directory;

  @override
  void initState() {
    super.initState();
    _date = schoolDate(ref.read(clockProvider).value ?? DateTime.now());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _index(Map<RoomBlock, List<FreeRoom>> rooms) {
    if (identical(_rooms, rooms)) return;
    _rooms = rooms;
    _directory = null;
    _allRooms.clear();
    _freeBlocksByRoom.clear();
    _freeIdsByBlock.clear();
    _campuses.clear();
    for (final entry in rooms.entries) {
      final ids = _freeIdsByBlock[entry.key] = <RoomId>{};
      for (final r in entry.value) {
        final id = r.id;
        _allRooms[id] = r;
        ids.add(id);
        (_freeBlocksByRoom[id] ??= <RoomBlock>{}).add(entry.key);
        if (r.campus.isNotEmpty) _campuses.add(r.campus);
      }
    }
  }

  Set<RoomBlock> _blocksOf(FreeRoom room) =>
      _freeBlocksByRoom[room.id] ?? const {};

  Future<void> _login() async {
    final previous = ref.read(eduSessionProvider).account?.username;
    final ok = await pushEduLogin(context);
    if (ok == true && mounted &&
        previous == ref.read(eduSessionProvider).account?.username) {
      ref.invalidate(roomQueriesProvider);
    }
  }

  void _choose(RoomBlock? exact) {
    if (exact == _exact) return;
    setState(() {
      _exact = exact;
      _longStreakOnly = false;
      _need.clear();
    });
  }

  Future<void> _chooseRange(int first) async {
    final range = await showModalBottomSheet<RoomBlock>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => _RangePicker(
        initial: _exact ?? RoomBlock.periods(first, first),
        timeOf: (block) => _stretchTime([block]),
      ),
    );
    if (mounted && range != null) _choose(range);
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = ref.watch(eduSessionProvider.select((s) => s.signedIn));
    final result = signedIn ? ref.watch(roomSearchProvider(_query)) : null;
    _index(result?.rooms ?? const {});
    final timetable = ref.watch(timetableProvider.select((s) => s.data));
    final now = ref.watch(clockProvider).value ?? DateTime.now();
    final today = schoolDate(now);
    final width = MediaQuery.sizeOf(context).width;
    final gutter = ((width - kReadableMaxWidth) / 2).clamp(12.0, 1e9);

    final cst = now.toUtc().add(const Duration(hours: 8));
    final minutes = cst.hour * 60 + cst.minute;
    final next = _date == today
        ? BellSeason.of(_date).table.where((p) => minutes < p.end).firstOrNull
        : null;
    final first = next?.index ?? 1;
    final anchor = kRoomBlocks.firstWhere(
      (b) => _need.isNotEmpty ? _need.contains(b) : b.to >= first,
    );
    Future<void> refresh() => ref.read(roomSearchProvider(_query).notifier).refresh();

    return AuroraBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('空教室'),
          backgroundColor: Colors.transparent,
          actions: [
            if (result != null)
              IconButton(
                tooltip: '刷新空教室',
                onPressed: result.loading.isEmpty ? refresh : null,
                icon: const Icon(Icons.refresh),
              ),
          ],
        ),
        body: result == null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const EmptyState(
                      icon: Icons.meeting_room_outlined,
                      title: '登录统一身份认证后可查询',
                      subtitle: '结合你的课表自动推荐课间与课前最顺路的空教室',
                    ),
                    FilledButton(
                      onPressed: _login,
                      child: const Text('去登录'),
                    ),
                  ],
                ),
              )
            : RefreshIndicator(
                onRefresh: refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 32),
                  children: [
                    _DayStrip(
                      today: today,
                      selected: _date,
                      onSelected: (d) => setState(() => _date = d),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ChoiceChip(
                          label: const Text('按时段'),
                          selected: _exact == null,
                          onSelected: (_) => _choose(null),
                        ),
                        ChoiceChip(
                          label: const Text('单节'),
                          selected: _exact != null && _exact!.from == _exact!.to,
                          onSelected: (v) {
                            if (v) _choose(RoomBlock.periods(first, first));
                          },
                        ),
                        ChoiceChip(
                          label: const Text('连续节次'),
                          selected: _exact != null && _exact!.from != _exact!.to,
                          onSelected: (_) => _chooseRange(first),
                        ),
                        if (next != null)
                          TextButton.icon(
                            icon: const Icon(Icons.schedule, size: 18),
                            label: Text(
                              '${minutes < next.start ? '下一节' : '当前'} · 第 $first 节',
                            ),
                            onPressed: () => _choose(RoomBlock.periods(first, first)),
                          ),
                      ],
                    ),
                    if (_exact == null)
                      _TimeFilter(
                        need: _need,
                        result: result,
                        timeOf: (b) => _stretchTime([b]),
                        onChanged: (b) => setState(() {
                          if (!_need.remove(b)) _need.add(b);
                          _longStreakOnly = false;
                        }),
                      )
                    else if (_exact!.from == _exact!.to)
                      Wrap(
                        spacing: 6,
                        children: [
                          for (var i = 1; i <= 11; i++)
                            ChoiceChip(
                              label: Text('$i 节'),
                              showCheckmark: false,
                              selected: _exact!.from == i,
                              onSelected: (_) => _choose(RoomBlock.periods(i, i)),
                            ),
                        ],
                      ),
                    if (_exact case final b?)
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        children: [
                          Text('第 ${b.label} · ${_stretchTime([b])}'),
                          TextButton(
                            onPressed: () => _chooseRange(first),
                            child: const Text('调整起止节次'),
                          ),
                        ],
                      ),
                    ..._status(result),
                    ..._browse(context, result, anchor, timetable, now),
                  ],
                ),
              ),
      ),
    );
  }

  List<Widget> _status(RoomResults result) {
    final errors = result.errors;
    final loading = result.loading.isNotEmpty;
    return [
      if (_exact == null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          child: Text(
            '已查 ${_rooms.length}/5 个时段 · ${_need.isEmpty ? '多选可找全程空闲的教室' : '所选时段须全部空闲'}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      if (loading)
        const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: LinearProgressIndicator(semanticsLabel: '正在查询空教室'),
        ),
      if (errors.isNotEmpty)
        NoticeStrip(
          margin: const EdgeInsets.only(bottom: 8),
          icon: Icons.warning_amber_outlined,
          error: true,
          text: [
            '${errors.keys.map((b) => b.label).join('、')} 未查到：'
                '${errors.values.last.message}',
            ?errors.values.last.hint,
          ].join('\n'),
          action: TextButton(
            onPressed: loading
                ? null
                : result.needsLogin
                ? _login
                : () => ref.read(roomSearchProvider(_query).notifier)
                    .refresh(failedOnly: true),
            child: Text(result.needsLogin ? '重新登录' : '重试未查到的时段'),
          ),
        ),
    ];
  }

  List<Widget> _suggestionSection(TermTimetable timetable, DateTime now) {
    final directory = _directory ??= RoomDirectory(_rooms.values);
    final suggestions = suggestRooms(
      timetable: timetable,
      date: _date,
      classes: timetable.classesOn(_date),
      free: _rooms,
      now: now,
      directory: directory,
      home: homeBuilding(timetable, _rooms, directory: directory),
    );
    suggestions.removeWhere((s) => s.rooms.isEmpty && s.building == null);
    if (suggestions.isEmpty) return const [];
    return [
      const _SectionTitle('给你挑的'),
      for (final s in suggestions)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _SuggestionCard(
            suggestion: s,
            time: _stretchTime(s.blocks),
            freeBlocks: _blocksOf,
            onRoom: _showRoomDay,
          ),
        ),
      const SizedBox(height: 6),
    ];
  }

  String _stretchTime(List<RoomBlock> blocks) {
    final t = ref.read(timetableProvider).data;
    final start =
        t?.period(blocks.first.from, on: _date) ??
        _bell(blocks.first.from, _date);
    final end =
        t?.period(blocks.last.to, on: _date) ?? _bell(blocks.last.to, _date);
    if (start == null || end == null) return '';
    return '${_hm(start.start)}–${_hm(end.end)}';
  }

  // ---------------------------------------------------------------------------
  // 全部空教室
  // ---------------------------------------------------------------------------

  List<Widget> _browse(
    BuildContext context,
    RoomResults result,
    RoomBlock anchor,
    TermTimetable? timetable,
    DateTime now,
  ) {
    final theme = Theme.of(context);
    final q = _search.text.trim().toUpperCase();
    final buildings = <String>{};
    final groups = <String, List<FreeRoom>>{};
    final until = <RoomId, String>{};
    final overview = _exact == null;
    final showStreak = overview && (_longStreakOnly || _need.isNotEmpty);
    var count = 0;
    for (final room in _allRooms.values) {
      if (_studyOnly && !isStudyRoom(room)) continue;
      if (_campus != null && room.campus != _campus) continue;
      if (room.building.isNotEmpty) buildings.add(room.building);
      if (_building != null && room.building != _building) continue;
      if (q.isNotEmpty &&
          !room.name.toUpperCase().contains(q) &&
          !room.building.toUpperCase().contains(q)) {
        continue;
      }
      if (_need.isNotEmpty && !_blocksOf(room).containsAll(_need)) continue;
      if (showStreak) {
        final run = consecutiveFreeRun(room.id, anchor, _freeIdsByBlock);
        if (_longStreakOnly && run.count < 2) continue;
        if (run.lastBlock case final last?) {
          until[room.id] = _hm(BellSeason.of(_date).table[last.to - 1].end);
        }
      }
      final building = room.building.isEmpty ? '其他' : room.building;
      (groups[building] ??= []).add(room);
      count++;
    }
    Widget group(String building, List<FreeRoom> rooms) {
      final open = _open.contains(building) || q.isNotEmpty ||
          _building != null || groups.length == 1;
      if (open) {
        rooms.sort((a, b) {
          final c = _blocksOf(b).length.compareTo(_blocksOf(a).length);
          return c == 0 ? a.name.compareTo(b.name) : c;
        });
      }
      return _BuildingGroup(
        building: building,
        rooms: rooms,
        open: open,
        onToggle: () => setState(() {
          if (!_open.remove(building)) _open.add(building);
        }),
        freeBlocks: overview ? _blocksOf : null,
        until: until,
        onRoom: _showRoomDay,
      );
    }
    final loading = result.loading.isNotEmpty;
    final uncertain = result.errors.isNotEmpty || loading;
    final filtered = _need.isNotEmpty || q.isNotEmpty ||
        _building != null || _campus != null || _longStreakOnly;
    return [
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: '教室名，如 N8 或 理科楼',
                isDense: true,
                suffixIcon: q.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空',
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _search.clear();
                          setState(() {});
                        },
                      ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(width: 8),
          _BuildingButton(
            buildings: buildings.toList()..sort(),
            selected: _building,
            onSelected: (b) => setState(() => _building = b),
          ),
        ],
      ),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilterChip(
            label: const Text('只看普通教室'),
            selected: _studyOnly,
            onSelected: (v) => setState(() => _studyOnly = v),
          ),
          if (overview && (anchor != kRoomBlocks.last || _longStreakOnly))
            FilterChip(
              label: Text('${anchor.label}起连空两时段'),
              selected: _longStreakOnly,
              onSelected: (v) => setState(() => _longStreakOnly = v),
            ),
          if (_campuses.length > 1 || _campus != null)
            for (final c in ({..._campuses, ?_campus}.toList()..sort()))
              FilterChip(
                label: Text(c),
                selected: _campus == c,
                onSelected: (v) => setState(() {
                  _campus = v ? c : null;
                  _building = null;
                }),
              ),
          if (filtered)
            TextButton(
              onPressed: () => setState(() {
                _need.clear();
                _longStreakOnly = false;
                _building = null;
                _campus = null;
                _search.clear();
              }),
              child: const Text('清空筛选'),
            ),
        ],
      ),
      if (overview && !filtered && timetable != null && _rooms.isNotEmpty)
        ..._suggestionSection(timetable, now),
      if (_rooms.isNotEmpty && count > 0) ...[
        _SectionTitle('${uncertain ? '已查到 ' : ''}$count 间'
            '${overview && !showStreak ? '这天有空' : '符合所选时段'}'),
        if (overview)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              '右侧五格依次对应 1–2 至 9–11 节，亮色为已确认空闲',
              style: theme.textTheme.bodySmall,
            ),
          ),
        for (final e in groups.entries) group(e.key, e.value),
      ] else if (!uncertain)
        const EmptyState(
          icon: Icons.search_off_outlined,
          title: '没有符合条件的空教室',
          subtitle: '试试放宽时段、教学楼或「只看普通教室」筛选',
        )
      else if (loading)
        const Center(child: Text('正在查询空教室…'))
      else if (_rooms.isNotEmpty)
        const Text('已查到的时段中暂无匹配，请重试未查到的时段。'),
    ];
  }

  void _showRoomDay(FreeRoom room) {
    final theme = Theme.of(context);
    final name = room.name;
    final query = _query;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '复制',
                      icon: const Icon(Icons.copy_outlined),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: name));
                        showToast(context, '已复制 $name');
                      },
                    ),
                  ],
                ),
                Text(
                  [
                    '${_date.month}月${_date.day}日',
                    room.campus,
                    room.building,
                    if ((room.seats ?? 0) > 0) '${room.seats} 座',
                  ].where((s) => s.isNotEmpty).join(' · '),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                Consumer(
                  builder: (context, ref, _) {
                    final result = ref.watch(roomSearchProvider(query));
                    return Column(
                      children: [
                        for (final b in result.blocks)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: Text(b.label),
                            subtitle: Text(_stretchTime([b])),
                            trailing: switch (result.rooms[b]) {
                              null => Text(
                                result.errors.containsKey(b) ? '没查到' : '查询中',
                              ),
                              final rows when rows.any((r) => r.id == room.id) =>
                                const StatusPill(label: '空闲', color: Colors.green),
                              _ => StatusPill(
                                label: '非全程空闲',
                                color: theme.colorScheme.error,
                              ),
                            },
                          ),
                      ],
                    );
                  },
                ),
                if (query.exact != null && room.freeTimes.isNotEmpty)
                  Text('学校标注的空闲时间：${room.freeTimes}'),
                const Text('仅表示教务系统未排课，实际开放与使用情况以现场为准。'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The built-in NWAFU bell time of [period] on [date], for when no timetable
/// is cached yet.
ClassPeriod? _bell(int period, DateTime date) =>
    BellSeason.of(date).table.where((p) => p.index == period).firstOrNull;

String _hm(int minutes) =>
    '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}';

class _RangePicker extends StatefulWidget {
  const _RangePicker({required this.initial, required this.timeOf});
  final RoomBlock initial;
  final String Function(RoomBlock) timeOf;

  @override
  State<_RangePicker> createState() => _RangePickerState();
}

class _RangePickerState extends State<_RangePicker> {
  late int _from = widget.initial.from;
  late int _to = widget.initial.to;

  @override
  Widget build(BuildContext context) {
    final range = RoomBlock.periods(_from, _to);
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('连续节次', style: theme.textTheme.titleLarge),
            for (final start in [true, false]) ...[
              const SizedBox(height: 12),
              Text(start ? '开始节次' : '结束节次'),
              Wrap(
                spacing: 6,
                children: [
                  for (var i = 1; i <= 11; i++)
                    ChoiceChip(
                      label: Text('$i 节'),
                      showCheckmark: false,
                      selected: i == (start ? _from : _to),
                      onSelected: !start && i < _from
                          ? null
                          : (_) => setState(() {
                              if (start) {
                                _from = i;
                                if (_to < i) _to = i;
                              } else {
                                _to = i;
                              }
                            }),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Text('第 ${range.label} · ${widget.timeOf(range)}'),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => Navigator.pop(context, range),
              child: const Text('查全程空闲的教室'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8, left: 4),
    child: Text(
      text,
      style: Theme.of(
        context,
      ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
    ),
  );
}

class _DayStrip extends StatelessWidget {
  const _DayStrip({
    required this.today,
    required this.selected,
    required this.onSelected,
  });
  final DateTime today;
  final DateTime selected;
  final ValueChanged<DateTime> onSelected;

  @override
  Widget build(BuildContext context) {
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 58),
      child: Row(
        children: [
          for (var i = 0; i < 7; i++)
            if (today.add(Duration(days: i)) case final d)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Material(
                    color: selected == d
                        ? scheme.primary
                        : scheme.surface.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => onSelected(d),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 2,
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              switch (i) {
                                0 => '今天',
                                1 => '明天',
                                _ => '周${names[d.weekday - 1]}',
                              },
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: selected == d
                                    ? scheme.onPrimary
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              '${d.day}',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: selected == d ? scheme.onPrimary : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

/// Five dots for 1-2 … 9-11: filled where the room is free.
class _FreeStrip extends StatelessWidget {
  const _FreeStrip({required this.free, this.highlight = const {}});
  final Set<RoomBlock> free;
  final Set<RoomBlock> highlight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final b in kRoomBlocks)
          Container(
            width: 14,
            height: 6,
            margin: const EdgeInsets.only(left: 2),
            decoration: BoxDecoration(
              color: free.contains(b)
                  ? (highlight.contains(b)
                        ? scheme.primary
                        : Colors.green.withValues(alpha: 0.75))
                  : scheme.outlineVariant.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    );
  }
}

class _RoomRow extends StatelessWidget {
  const _RoomRow({
    required this.room,
    required this.free,
    required this.onTap,
    this.highlight = const {},
    this.until,
    this.star = false,
    this.showBuilding = true,
  });
  final FreeRoom room;
  final Set<RoomBlock>? free;
  final String? until;
  final Set<RoomBlock> highlight;
  final VoidCallback onTap;
  final bool star;
  final bool showBuilding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sub = [
      if (showBuilding) room.building,
      room.campus,
      if ((room.seats ?? 0) > 0) '${room.seats} 座',
      if (until != null) '可用至 $until',
    ].where((s) => s.isNotEmpty).join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      onLongPress: () {
        Clipboard.setData(ClipboardData(text: room.name));
        showToast(context, '已复制 ${room.name}');
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            if (star) ...[
              Icon(
                Icons.star_rounded,
                size: 18,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    room.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            if (free case final blocks?) ...[
              const SizedBox(width: 8),
              Tooltip(
                message: '已确认空闲：${kRoomBlocks.where(blocks.contains).map((b) => b.label).join('、')}',
                child: _FreeStrip(free: blocks, highlight: highlight),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SuggestionCard extends StatefulWidget {
  const _SuggestionCard({
    required this.suggestion,
    required this.time,
    required this.freeBlocks,
    required this.onRoom,
  });
  final RoomSuggestion suggestion;
  final String time;
  final Set<RoomBlock> Function(FreeRoom) freeBlocks;
  final ValueChanged<FreeRoom> onRoom;

  @override
  State<_SuggestionCard> createState() => _SuggestionCardState();
}

class _SuggestionCardState extends State<_SuggestionCard> {
  bool _more = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.suggestion;
    final theme = Theme.of(context);
    final rooms = _more ? s.rooms : s.rooms.take(3).toList();
    final highlight = s.blocks.toSet();
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                switch (s.kind) {
                  SuggestionKind.beforeClass => Icons.wb_twilight_outlined,
                  SuggestionKind.between => Icons.coffee_outlined,
                  SuggestionKind.afterClass => Icons.nightlight_outlined,
                  SuggestionKind.freeDay => Icons.event_seat_outlined,
                },
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text(widget.time, style: theme.textTheme.bodySmall),
            ],
          ),
          if (s.anchorRoom != null) ...[
            const SizedBox(height: 8),
            // Where the class is: the fact the whole card hangs on.
            _ClassPlace(
              label: s.kind == SuggestionKind.afterClass ? '上一节' : '下一节',
              room: s.anchorRoom!,
              building: s.building,
              course: s.reason,
            ),
          ] else ...[
            const SizedBox(height: 2),
            Text(s.reason, style: theme.textTheme.bodySmall),
          ],
          if (s.sameRoom != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '这间教室这段时间空着，可以直接去那儿',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          const SizedBox(height: 4),
          if (s.rooms.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                s.building == null
                    ? '这段时间没有空教室'
                    : '${s.building}这段时间没有空教室，可以在下面按楼找',
                style: theme.textTheme.bodySmall,
              ),
            )
          else ...[
            if (s.building != null && s.sameRoom == null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '同在${s.building}',
                  style: theme.textTheme.labelMedium,
                ),
              ),
            for (final r in rooms)
              _RoomRow(
                room: r.room,
                free: widget.freeBlocks(r.room),
                highlight: highlight,
                star: r.room == s.sameRoom,
                showBuilding: false,
                onTap: () => widget.onRoom(r.room),
              ),
          ],
          if (s.rooms.length > 3)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => setState(() => _more = !_more),
                child: Text(_more ? '收起' : '再看 ${s.rooms.length - 3} 间'),
              ),
            ),
        ],
      ),
    );
  }
}

/// The class next to a free stretch: room in large type, building and course
/// beside it.
class _ClassPlace extends StatelessWidget {
  const _ClassPlace({
    required this.label,
    required this.room,
    required this.building,
    required this.course,
  });
  final String label;
  final String room;
  final String? building;
  final String course;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.place, color: scheme.primary, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  room,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
                Text(
                  [label, course, if (building != null) building!].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TimeFilter extends StatelessWidget {
  const _TimeFilter({
    required this.need,
    required this.result,
    required this.timeOf,
    required this.onChanged,
  });
  final Set<RoomBlock> need;
  final RoomResults result;
  final String Function(RoomBlock) timeOf;
  final ValueChanged<RoomBlock> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        for (final b in kRoomBlocks)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Material(
                color: need.contains(b)
                    ? scheme.primaryContainer
                    : scheme.surface.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => onChanged(b),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      children: [
                        Semantics(
                          selected: need.contains(b),
                          button: true,
                          child: FittedBox(
                            child: Text(
                              b.label.replaceAll(' 节', ''),
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: need.contains(b)
                                    ? scheme.onPrimaryContainer
                                    : null,
                              ),
                            ),
                          ),
                        ),
                        FittedBox(
                          child: Text(
                            timeOf(b).split('–').first,
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        FittedBox(
                          child: Text(
                            result.errors.containsKey(b)
                                ? '未查到'
                                : result.loading.contains(b)
                                ? '查询中'
                                : '${result.rooms[b]!.length} 间',
                            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: result.errors.containsKey(b)
                                  ? scheme.error
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _BuildingButton extends StatelessWidget {
  const _BuildingButton({
    required this.buildings,
    required this.selected,
    required this.onSelected,
  });
  final List<String> buildings;
  final String? selected;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: '选教学楼',
      onSelected: (v) => onSelected(v.isEmpty ? null : v),
      itemBuilder: (_) => [
        const PopupMenuItem(value: '', child: Text('全部教学楼')),
        for (final b in buildings) PopupMenuItem(value: b, child: Text(b)),
      ],
      child: Chip(
        avatar: const Icon(Icons.apartment_outlined, size: 18),
        label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 84),
          child: Text(
            selected ?? '教学楼',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

class _BuildingGroup extends StatelessWidget {
  const _BuildingGroup({
    required this.building,
    required this.rooms,
    required this.open,
    required this.onToggle,
    required this.freeBlocks,
    required this.until,
    required this.onRoom,
  });
  final String building;
  final List<FreeRoom> rooms;
  final bool open;
  final VoidCallback onToggle;
  final Set<RoomBlock> Function(FreeRoom)? freeBlocks;
  final Map<RoomId, String> until;
  final ValueChanged<FreeRoom> onRoom;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GlassCard(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Column(
          children: [
            InkWell(
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        building,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text('${rooms.length} 间', style: theme.textTheme.bodySmall),
                    Icon(open ? Icons.expand_less : Icons.expand_more),
                  ],
                ),
              ),
            ),
            if (open)
              for (final r in rooms)
                _RoomRow(
                  room: r,
                  free: freeBlocks?.call(r),
                  until: until[r.id],
                  showBuilding: false,
                  onTap: () => onRoom(r),
                ),
          ],
        ),
      ),
    );
  }
}
