/// Courses page: category tabs, search, filters, and course cards with
/// per-class grab / monitor actions. On wide windows it is master-detail: the
/// course list on the left and the selected course's classes on the right.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/monitor_providers.dart';
import '../app/providers.dart';
import '../core/constants.dart';
import '../core/errors.dart';
import '../data/course_advisor.dart';
import '../data/course_facets.dart';
import '../data/models.dart';
import '../data/monitor_engine.dart';
import '../data/param_builders.dart';
import 'course_advisor_sheet.dart';
import 'courses_controller.dart';
import 'home_page.dart' show creditInfoProvider;
import 'layout.dart';
import 'teaching_class_tile.dart';
import 'widgets.dart';
import 'widgets/glass.dart';

/// Available width at which the course browser splits into list + detail.
const double _kMasterDetailBreakpoint = 1000;

/// The shown account's courses controller.
final coursesProvider = Provider<CoursesController>((ref) {
  final id = ref.watch(activeAccountIdProvider);
  if (id == null) throw StateError('no account is signed in');
  return ref.watch(coursesOfProvider(id).notifier);
});

final coursesStateProvider = Provider<CoursesState>((ref) {
  final id = ref.watch(activeAccountIdProvider);
  if (id == null) return CoursesState();
  return ref.watch(coursesOfProvider(id));
});

class CoursesPage extends ConsumerStatefulWidget {
  const CoursesPage({super.key});

  @override
  ConsumerState<CoursesPage> createState() => _CoursesPageState();
}

class _CoursesPageState extends ConsumerState<CoursesPage> {
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  /// Key of the course shown in the detail pane (wide layout only).
  String? _selectedKey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = ref.read(coursesStateProvider);
      _searchCtrl.text = state.query;
      if (!state.loadedOnce && !state.loading) ref.read(coursesProvider).load();
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  static String _keyOf(CourseRow row) => row.courseNumber.isNotEmpty
      ? row.courseNumber
      : '${row.courseName}|'
            '${row.teachingClasses.isNotEmpty ? row.teachingClasses.first.teachingClassId : ''}';

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(coursesStateProvider);
    final ctrl = ref.watch(coursesProvider);
    ref.listen(activeAccountIdProvider, (_, id) {
      _searchDebounce?.cancel();
      _selectedKey = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || id == null || ref.read(activeAccountIdProvider) != id) {
          return;
        }
        final next = ref.read(coursesStateProvider);
        _searchCtrl.text = next.query;
        if (!next.loadedOnce && !next.loading) ref.read(coursesProvider).load();
      });
    });
    final batch = ref.watch(sessionProvider.select((s) => s.activeBatch));
    final sysParams =
        ref.watch(sysParamsProvider).asData?.value ?? SysParams.empty;
    // Each round says which categories it exposes (display* flags); offer
    // only those, as the official tab bar does.
    final kinds = [
      for (final k in CourseKind.values)
        if (batch == null || batch.showsKind(k)) k,
    ];

    return LayoutBuilder(
      key: ValueKey((ctrl.accountId, batch?.code, state.kind)),
      builder: (context, constraints) {
        final wide = constraints.maxWidth >=
            _kMasterDetailBreakpoint * layoutTextScale(context);
        final controls = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _Header(
              kind: state.kind,
              kinds: kinds,
              labelOf: sysParams.tabName,
              onKind: (kind, {courseCode}) {
                _searchDebounce?.cancel();
                _searchCtrl.text = courseCode ?? state.query;
                _selectedKey = courseCode;
                ctrl.setKind(kind, courseCode: courseCode);
              },
              searchCtrl: _searchCtrl,
              onSearch: (q) {
                _searchDebounce?.cancel();
                ctrl.setQuery(q);
                if (!state.paged) ctrl.load();
              },
              onLocalQueryChanged: (q) {
                _searchDebounce?.cancel();
                _searchDebounce = Timer(
                  const Duration(milliseconds: 150),
                  () {
                    if (mounted) ctrl.setQuery(q);
                  },
                );
              },
              onRefresh: state.loading ? null : ctrl.refreshCatalogOrCourses,
              wide: wide,
              filtersActive: state.filters.isActive,
              onFilters: () => _showFilters(ctrl, state.kind, batch?.code),
            ),
            if (state.paged && (!state.catalogComplete || state.loading))
              NoticeStrip(
                icon: state.catalogComplete
                    ? Icons.offline_pin_outlined
                    : Icons.download_outlined,
                text: state.loading
                    ? '正在后台下载目录：${state.catalogDownloaded}'
                        '${state.totalCount > 0 ? ' / ${state.totalCount}' : ''} 个班'
                        '${state.catalogComplete ? '；继续使用原完整缓存' : '；已下载部分可搜索'}'
                    : state.catalogComplete
                        ? '完整目录已保存本机${state.cachedAt == null ? '' : '（${_ago(state.cachedAt!)}）'}；搜索和翻页无需联网'
                        : '目录尚未完整：已保存 ${state.catalogDownloaded} 个班；搜索仅覆盖已下载部分',
                action: state.loading
                    ? null
                    : TextButton(
                        onPressed: ctrl.refreshCatalogOrCourses,
                        child: Text(state.catalogComplete ? '更新目录' : '继续下载'),
                      ),
              ),
            if (state.loading && state.rows.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
            if (!state.paged && state.cachedAt != null)
              NoticeStrip(
                icon: Icons.history,
                text: state.loading
                    ? '显示的是 ${_ago(state.cachedAt!)}的缓存，正在刷新'
                    : '显示的是 ${_ago(state.cachedAt!)}的缓存，刷新失败',
              ),
            if (state.error != null && state.rows.isNotEmpty)
              NoticeStrip(
                icon: Icons.cloud_off_outlined,
                error: true,
                text: '刷新失败：${state.error}',
                action: TextButton(
                    onPressed: ctrl.refreshCatalogOrCourses,
                    child: const Text('重试')),
              ),
          ],
        );
        return Column(
          children: [
            // Keep results reachable in landscape and with an open keyboard.
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: constraints.maxHeight * .64),
              child: SingleChildScrollView(primary: false, child: controls),
            ),
            Expanded(
              child: wide
                  ? _wideBody(context, state, ctrl, constraints.maxWidth)
                  : _compactBody(context, state, ctrl),
            ),
            if (state.paged && state.pageCount > 1)
              _Pager(state: state, onPage: ctrl.goToPage),
          ],
        );
      },
    );
  }

  void _showFilters(CoursesController ctrl, CourseKind kind, String? batch) {
    FocusScope.of(context).unfocus();
    showAdaptiveSheet<void>(
      context,
      scrollControlled: true,
      builder: (context) => Consumer(builder: (context, ref, _) {
        final state = ref.watch(coursesStateProvider);
        final current = ref.watch(activeAccountIdProvider) == ctrl.accountId &&
            ref.watch(sessionProvider).activeBatch?.code == batch &&
            state.kind == kind && identical(ref.watch(coursesProvider), ctrl);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: const Text('筛选课程'),
                trailing: TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('完成'),
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: current
                      ? Column(mainAxisSize: MainAxisSize.min, children: [
                          if (kind == CourseKind.xgxk) const _CreditRequirementStrip(),
                          _FilterBar(state: state, ctrl: ctrl),
                        ])
                      : const Text('账号、轮次或课程类别已切换，请重新打开筛选'),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return '刚才';
    if (d.inHours < 1) return '${d.inMinutes} 分钟前';
    if (d.inDays < 1) return '${d.inHours} 小时前';
    return '${d.inDays} 天前';
  }

  /// Full-page placeholder for loading / error / empty states, or null when
  /// there are rows to show.
  Widget? _placeholder(CoursesState state, CoursesController ctrl) {
    if (state.loading && state.rows.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null && state.rows.isEmpty) {
      return _ErrorState(
          message: state.error!, onRetry: ctrl.refreshCatalogOrCourses);
    }
    if (!state.loadedOnce) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.rows.isEmpty) {
      return const EmptyState(icon: Icons.search_off, title: '没有课程');
    }
    if (state.visibleRows.isEmpty) {
      return const EmptyState(
          icon: Icons.filter_alt_off_outlined, title: '筛选后没有课程');
    }
    return null;
  }

  Widget _compactBody(
      BuildContext context, CoursesState state, CoursesController ctrl) {
    final placeholder = _placeholder(state, ctrl);
    if (placeholder != null) return placeholder;
    final rows = state.visibleRows;
    return RefreshIndicator(
      onRefresh: ctrl.refreshCatalogOrCourses,
      child: ListView.separated(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        itemCount: rows.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, i) => _CourseCard(
          key: ValueKey(_keyOf(rows[i])),
          row: rows[i],
          kind: state.kind,
          initiallyExpanded: _selectedKey == rows[i].courseNumber &&
              state.query == rows[i].courseNumber,
        ),
      ),
    );
  }

  Widget _wideBody(BuildContext context, CoursesState state,
      CoursesController ctrl, double width) {
    final placeholder = _placeholder(state, ctrl);
    if (placeholder != null) return placeholder;

    final rows = state.visibleRows;
    CourseRow? selected;
    for (final row in rows) {
      if (_keyOf(row) == _selectedKey) {
        selected = row;
        break;
      }
    }
    selected ??= rows.first;
    final selectedKey = _keyOf(selected);
    final listWidth = (width * 0.36).clamp(360.0, 520.0);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: listWidth,
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 24),
            itemCount: rows.length,
            separatorBuilder: (_, __) => const SizedBox(height: 4),
            itemBuilder: (context, i) {
              final row = rows[i];
              final key = _keyOf(row);
              return _CourseListTile(
                row: row,
                selected: key == selectedKey,
                onTap: () => setState(() => _selectedKey = key),
              );
            },
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(
          child: _CourseDetailPane(
            key: ValueKey(selectedKey),
            row: selected,
            kind: state.kind,
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.kind,
    required this.kinds,
    required this.labelOf,
    required this.onKind,
    required this.searchCtrl,
    required this.onSearch,
    required this.onLocalQueryChanged,
    required this.onRefresh,
    required this.wide,
    required this.filtersActive,
    required this.onFilters,
  });

  final CourseKind kind;
  final List<CourseKind> kinds;
  final String Function(CourseKind) labelOf;
  final void Function(CourseKind, {String? courseCode}) onKind;
  final TextEditingController searchCtrl;
  final ValueChanged<String> onSearch;
  final ValueChanged<String> onLocalQueryChanged;
  final VoidCallback? onRefresh;
  final bool wide;
  final bool filtersActive;
  final VoidCallback onFilters;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width < 550 * layoutTextScale(context);
    final search = TextField(
      controller: searchCtrl,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: kind.isBrowseOnly ? '本地搜索课程名、课程号或教师' : '课程名或课程号',
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        prefixIcon: compact ? null : const Icon(Icons.search),
        suffixIcon: ValueListenableBuilder(
          valueListenable: searchCtrl,
          builder: (_, value, __) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (value.text.isNotEmpty)
                IconButton(
                  tooltip: '清空搜索',
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    searchCtrl.clear();
                    onSearch('');
                  },
                ),
              if (!compact || value.text.isEmpty)
                IconButton(
                icon: Icon(compact ? Icons.search : Icons.arrow_forward),
                tooltip: '搜索',
                onPressed: () => onSearch(searchCtrl.text.trim()),
              ),
            ],
          ),
        ),
      ),
      onChanged: kind.isBrowseOnly ? onLocalQueryChanged : null,
      onSubmitted: (q) => onSearch(q.trim()),
    );
    final chips = Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 28 + MediaQuery.textScalerOf(context).scale(20),
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(horizontal: wide ? 0 : 12),
              children: [
                for (final k in kinds)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ChoiceChip(
                      label: Text(labelOf(k)),
                      selected: k == kind,
                      onSelected: (_) => onKind(k),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (kinds.length > 1)
          PopupMenuButton<CourseKind>(
            tooltip: '全部课程类别',
            initialValue: kind,
            icon: const Icon(Icons.arrow_drop_down_circle_outlined),
            onSelected: onKind,
            itemBuilder: (_) => [
              for (final k in kinds)
                PopupMenuItem(value: k, child: Text(labelOf(k))),
            ],
          ),
      ],
    );

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
            child: Row(
              children: [
                Expanded(child: search),
                if (wide) Expanded(flex: 2, child: chips),
                CourseAdvisorButton(
                  kind: kind,
                  compact: compact || wide,
                  onKind: onKind,
                  classBuilder: (row, tc) => _CandidateClass(
                    row: row, teachingClass: tc, kind: kind,
                  ),
                ),
                IconButton(
                  tooltip: '筛选课程',
                  isSelected: filtersActive,
                  onPressed: onFilters,
                  icon: Badge(
                    isLabelVisible: filtersActive,
                    child: const Icon(Icons.tune),
                  ),
                ),
                IconButton(
                  tooltip: kind.isBrowseOnly ? '更新完整目录' : '刷新',
                  icon: const Icon(Icons.refresh),
                  onPressed: onRefresh,
                ),
              ],
            ),
          ),
          if (!wide) chips,
          const Divider(height: 1),
        ],
      ),
    );
  }
}

/// Grab / monitor / selection-prompt logic shared by the compact course card
/// and the wide detail pane, so both layouts behave identically.
mixin _CourseActions<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  String? _busyClassId;

  CoursesController get _ctrl => ref.read(coursesProvider);

  // Dialogs can outlive a tab/round switch. A confirmation belongs only to
  // the exact student, batch and category from which the action was started.
  (String?, String?, String?, CourseKind) get _actionScope {
    final session = ref.read(sessionProvider);
    return (
      ref.read(activeAccountIdProvider),
      session.student?.studentCode,
      session.activeBatch?.code,
      ref.read(coursesStateProvider).kind,
    );
  }

  /// The active round is a 预选 (volunteer) round.
  bool get _volunteerRound =>
      ref.read(sessionProvider).activeBatch?.isVolunteerRound ?? false;

  /// Asks which volunteer grade to file. Prefers the grades the server says
  /// this course still accepts (course/volunteer.do); when that list is empty
  /// (it is, for every course on this deployment) falls back to the global
  /// grade dictionary. Returns null when the user cancels.
  Future<String?> _pickVolunteerGrade(TeachingClass tc) async {
    var grades = <VolunteerGrade>[];
    try {
      grades = await _ctrl.fetchVolunteerGrades(tc);
    } catch (_) {
      // Fall through to the global list.
    }
    if (!mounted) return null;
    if (grades.isEmpty) {
      try {
        grades = await ref.read(infoServiceProvider).fetchVolunteerGrades();
      } catch (_) {}
    }
    if (!mounted) return null;
    if (grades.isEmpty) {
      grades = [
        for (var i = 1; i <= 5; i++) VolunteerGrade(grade: '$i', name: '第$i志愿'),
      ];
    }
    return showAdaptiveSheet<String>(
      context,
      maxWidth: 420,
      builder: (context) => _VolunteerGradePicker(tc: tc, grades: grades),
    );
  }

  Future<bool> _confirmConflict(TeachingClass tc,
      {required bool monitor}) async {
    final proceed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('时间冲突'),
        content: Text(
          '${tc.conflictDesc.isNotEmpty ? '${tc.conflictDesc}\n\n' : ''}'
          '学校系统一般会拒绝有冲突的选课，除非先退掉冲突的课程。'
          '${monitor ? '\n\n有空位时是否仍然提交？' : ''}',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(monitor ? '只监控不提交' : '取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(monitor ? '有空位就提交' : '仍要提交')),
        ],
      ),
    );
    return proceed ?? false;
  }

  Future<void> _grab(TeachingClass tc) async {
    if (_busyClassId != null) return;
    final origin = _actionScope;
    setState(() => _busyClassId = tc.teachingClassId);
    try {
      if (tc.isConflict && !await _confirmConflict(tc, monitor: false)) return;
      if (!mounted || origin != _actionScope) return;
      String? grade;
      if (_volunteerRound) {
        grade = await _pickVolunteerGrade(tc);
        if (grade == null || !mounted || origin != _actionScope) return;
      }
      final selections = await _resolveSelectionsIfNeeded(tc);
      if (selections == null || !mounted || origin != _actionScope) return;
      final (testId, book) = selections;
      final outcome = await _ctrl.grabNow(tc,
          testTeachingClassId: testId,
          bookSelection: book,
          volunteerGrade: grade);
      if (!mounted) return;
      if (outcome.success || outcome.pending) {
        showToast(context, outcome.message,
            success: outcome.success ? true : null);
      } else {
        final err = AppError.fromBusiness(outcome.code, outcome.message);
        showToast(
          context,
          err.hint != null ? '${err.message}\n${err.hint}' : err.message,
          success: false,
        );
      }
    } on MissingSelectionError catch (e) {
      if (mounted) showToast(context, e.reason, success: false);
    } catch (e) {
      if (mounted) showToast(context, '$e', success: false);
    } finally {
      if (mounted) setState(() => _busyClassId = null);
    }
  }

  Future<void> _toggleMonitor(TeachingClass tc, {required bool watched}) async {
    if (_busyClassId != null) return;
    final origin = _actionScope;
    if (watched) {
      _ctrl.removeFromMonitor(tc);
      showToast(context, '已取消监控：${tc.courseName}');
      return;
    }
    setState(() => _busyClassId = tc.teachingClassId);
    try {
      var allowConflict = false;
      if (tc.isConflict) {
        // A conflicting class is polled but never submitted unless the user
        // opts in; ask up front instead of watching forever.
        allowConflict = await _confirmConflict(tc, monitor: true);
        if (!mounted || origin != _actionScope) return;
      }
      String? grade;
      if (_volunteerRound) {
        grade = await _pickVolunteerGrade(tc);
        if (grade == null || !mounted || origin != _actionScope) return;
      }
      final selections = await _resolveSelectionsIfNeeded(tc);
      if (selections == null || !mounted || origin != _actionScope) return;
      final (testId, book) = selections;
      final watch = _ctrl.addToMonitor(tc,
          testTeachingClassId: testId,
          bookSelection: book,
          volunteerGrade: grade,
          allowConflict: allowConflict);
      if (!mounted) return;
      final needsSetup = watch.status == WatchStatus.needsSetup;
      showToast(
        context,
        needsSetup ? '已加入监控，还需完成实验课或教材选择' : '已加入监控：${tc.courseName}',
        success: !needsSetup,
      );
    } catch (e) {
      if (mounted) showToast(context, '$e', success: false);
    } finally {
      if (mounted) setState(() => _busyClassId = null);
    }
  }

  /// Prompts for every required experiment/textbook choice. A null result means
  /// the user cancelled, so callers must not submit or create an incomplete watch.
  Future<(String?, String?)?> _resolveSelectionsIfNeeded(
      TeachingClass tc) async {
    String? testId;
    String? book;
    if (tc.hasTest && tc.testTeachingClassId.isEmpty) {
      testId = await _pickTestClass(tc);
      if (testId == null || testId.isEmpty || !mounted) return null;
    } else if (tc.hasTest) {
      testId = tc.testTeachingClassId;
    }
    // The official page only asks about textbooks when the round has
    // ordering open (batch canSelectBook); otherwise needBook is not sent.
    final orderingOpen =
        ref.read(sessionProvider).activeBatch?.canSelectBook ?? true;
    if (tc.hasBook && orderingOpen) {
      final sel = await _promptTextbookSelection(tc);
      if (sel == null) return null;
      book = sel.jcxx;
      if (book.isEmpty) book = null;
    }
    return (testId, book);
  }

  Future<String?> _pickTestClass(TeachingClass tc) async {
    final list = await _ctrl.fetchTestCourses(tc);
    if (!mounted) return null;
    if (list.isEmpty) {
      showToast(context, '没有可选的实验教学班', success: false);
      return null;
    }
    return showAdaptiveSheet<String>(
      context,
      builder: (context) => TestClassPicker(list: list),
    );
  }

  Future<TextbookSelection?> _promptTextbookSelection(TeachingClass tc) async {
    final session = ref.read(sessionProvider);
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) return null;
    try {
      final options = await fetchAnnotatedTextbookOptions(
        course: ref.read(courseServiceProvider),
        info: ref.read(infoServiceProvider),
        studentCode: student.studentCode,
        batchCode: batch.code,
        teachingClassId: tc.teachingClassId,
      );
      if (!mounted) return null;
      if (options.isEmpty) {
        return TextbookSelection(tc.needBook.isNotEmpty ? tc.needBook : '', []);
      }
      return showAdaptiveSheet<TextbookSelection>(
        context,
        scrollControlled: true,
        builder: (context) => TextbookPicker(options: options),
      );
    } catch (_) {
      if (mounted) showToast(context, '获取教材信息失败', success: false);
      return null;
    }
  }

  Future<void> _checkCanChoose(TeachingClass tc) async {
    final session = ref.read(sessionProvider);
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) return;
    List<String> reasons;
    try {
      reasons = await ref.read(courseServiceProvider).fetchCanChooseReasons(
            studentCode: student.studentCode,
            teachingClassId: tc.teachingClassId,
            batchCode: batch.code,
          );
    } catch (e) {
      if (mounted) showToast(context, '$e', success: false);
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('${tc.courseName} ${tc.displayTitle}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final r in reasons)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(r),
              ),
            if (reasons.isEmpty) const Text('服务器没有给出原因'),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }

  Widget _tile(TeachingClass tc, CourseRow row, CourseKind kind,
      {bool bordered = true}) {
    final watched = ref.watch(watchActiveOfProvider(_ctrl.watchIdFor(tc)));
    final volunteerRound = ref.watch(
      sessionProvider.select((s) => s.activeBatch?.isVolunteerRound ?? false),
    );
    return TeachingClassTile(
      teachingClass: tc,
      kind: kind,
      bordered: bordered,
      browseOnly: kind.isBrowseOnly,
      volunteerRound: volunteerRound,
      courseAlreadyHeld: row.isHeld && !tc.isHeld,
      watched: watched,
      onGrab: () => _grab(tc),
      onMonitor: () => _toggleMonitor(tc, watched: watched),
      onRefresh: () => _ctrl.refresh(tc),
      onCheck: kind.isBrowseOnly ? () => _checkCanChoose(tc) : null,
      busy: _busyClassId == tc.teachingClassId,
    );
  }
}

class _CandidateClass extends ConsumerStatefulWidget {
  const _CandidateClass({
    required this.row,
    required this.teachingClass,
    required this.kind,
  });
  final CourseRow row;
  final TeachingClass teachingClass;
  final CourseKind kind;

  @override
  ConsumerState<_CandidateClass> createState() => _CandidateClassState();
}

class _CandidateClassState extends ConsumerState<_CandidateClass>
    with _CourseActions<_CandidateClass> {
  @override
  Widget build(BuildContext context) =>
      _tile(widget.teachingClass, widget.row, widget.kind, bordered: false);
}

class _ClassCount extends ConsumerWidget {
  const _ClassCount(this.classes);
  final List<TeachingClass> classes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final volunteer = ref.watch(
      sessionProvider.select((s) => s.activeBatch?.isVolunteerRound ?? false),
    );
    var open = 0;
    var known = 0;
    for (final tc in classes) {
      final seats = availableSeats(tc, volunteerRound: volunteer);
      if (seats == null) continue;
      known++;
      if (seats > 0) open++;
    }
    final allKnown = known == classes.length && known > 0;
    final colors = Theme.of(context).colorScheme;
    return Text(
      allKnown ? '$open/$known 班有余量' : '${classes.length} 班',
      style: TextStyle(
        color: allKnown && open == 0 ? colors.error : colors.onSurfaceVariant,
        fontSize: 12,
      ),
    );
  }
}

/// Course-level summary line: number, credit, category, department.
String courseMeta(CourseRow row) => [
      row.courseNumber,
      if (row.credit.isNotEmpty) '${row.credit} 学分',
      if (row.publicCourseType.isNotEmpty)
        row.publicCourseType
      else if (row.courseNatureName.isNotEmpty)
        row.courseNatureName,
      if (row.departmentName.isNotEmpty) row.departmentName,
    ].join('  ');

/// One course in the wide layout's list pane.
class _CourseListTile extends StatelessWidget {
  const _CourseListTile({
    required this.row,
    required this.selected,
    required this.onTap,
  });

  final CourseRow row;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final classes = row.teachingClasses;
    return Material(
      color: selected ? scheme.secondaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            row.courseName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700, fontSize: 15),
                          ),
                        ),
                        if (row.onlinePlatform.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          StatusPill(
                              label: row.onlinePlatform, color: Colors.teal),
                        ],
                        if (row.isHeld) ...[
                          const SizedBox(width: 6),
                          const StatusPill(
                              label: '已选',
                              color: Colors.green,
                              icon: Icons.check),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      courseMeta(row),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: scheme.onSurfaceVariant, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _ClassCount(classes),
              Icon(Icons.chevron_right,
                  size: 18,
                  color:
                      selected ? scheme.onSecondaryContainer : scheme.outline),
            ],
          ),
        ),
      ),
    );
  }
}

/// The wide layout's right pane: the selected course's teaching classes.
class _CourseDetailPane extends ConsumerStatefulWidget {
  const _CourseDetailPane({super.key, required this.row, required this.kind});
  final CourseRow row;
  final CourseKind kind;

  @override
  ConsumerState<_CourseDetailPane> createState() => _CourseDetailPaneState();
}

class _CourseDetailPaneState extends ConsumerState<_CourseDetailPane>
    with _CourseActions<_CourseDetailPane> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final row = widget.row;
    final classes = row.teachingClasses;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 24, 32),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                row.courseName,
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            if (row.isHeld)
              const Padding(
                padding: EdgeInsets.only(left: 8, top: 4),
                child: StatusPill(
                    label: '已选', color: Colors.green, icon: Icons.check),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${courseMeta(row)}  ${classes.length} 个教学班',
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
        ),
        const SizedBox(height: 16),
        if (classes.isEmpty)
          const EmptyState(icon: Icons.class_outlined, title: '没有教学班')
        else
          AdaptiveGrid(
            minColumnWidth: 440,
            maxColumns: 2,
            children: [
              for (final tc in classes)
                GlassCard(
                  padding: EdgeInsets.zero,
                  child: _tile(tc, row, widget.kind, bordered: false),
                ),
            ],
          ),
      ],
    );
  }
}

class _CourseCard extends ConsumerStatefulWidget {
  const _CourseCard({super.key, required this.row, required this.kind,
      required this.initiallyExpanded});
  final bool initiallyExpanded;
  final CourseRow row;
  final CourseKind kind;

  @override
  ConsumerState<_CourseCard> createState() => _CourseCardState();
}

class _CourseCardState extends ConsumerState<_CourseCard>
    with _CourseActions<_CourseCard> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final row = widget.row;
    final classes = row.teachingClasses;

    return GlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          InkWell(
            onTap: classes.isEmpty
                ? null
                : () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                row.courseName,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700, fontSize: 16),
                              ),
                            ),
                            if (row.onlinePlatform.isNotEmpty) ...[
                              const SizedBox(width: 6),
                              StatusPill(
                                  label: row.onlinePlatform,
                                  color: Colors.teal),
                            ],
                            if (row.isHeld) ...[
                              const SizedBox(width: 6),
                              const StatusPill(
                                  label: '已选',
                                  color: Colors.green,
                                  icon: Icons.check),
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          courseMeta(row),
                          style: TextStyle(
                              color: scheme.onSurfaceVariant, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  if (classes.isNotEmpty)
                    Row(
                      children: [
                        _ClassCount(classes),
                        Icon(_expanded ? Icons.expand_less : Icons.expand_more,
                            color: scheme.onSurfaceVariant),
                      ],
                    ),
                ],
              ),
            ),
          ),
          if (_expanded)
            for (final tc in classes) _tile(tc, row, widget.kind),
        ],
      ),
    );
  }
}

final _editionSuffixRe = RegExp(r'-\d{4}版');

/// The 通识 tab's credit requirements per category, the text the official
/// page shows above the 通识 list (studentInfo.spCourseDescription).
class _CreditRequirementStrip extends ConsumerWidget {
  const _CreditRequirementStrip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final status = ref.watch(creditInfoProvider);
    if (status.isLoading || status.hasError) return const SizedBox.shrink();
    final reqs = status.requireValue.requirements;
    if (reqs.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 24 + MediaQuery.textScalerOf(context).scale(20),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        itemCount: reqs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final r = reqs[i];
          final missing = PublicCreditGap(r).missing ?? 0.0;
          final short = missing > 0;
          return Tooltip(
            message: '${r.category}\n要求学分 ${r.required}，已修 ${r.earned}',
            child: Chip(
              visualDensity: VisualDensity.compact,
              backgroundColor: short ? scheme.secondaryContainer : null,
              label: Text(
                '${r.category.replaceAll(_editionSuffixRe, '')}  '
                '${r.earned.isEmpty ? '未知' : r.earned}/${r.required.isEmpty ? '未知' : r.required}'
                '${short ? ' · 差 ${creditText(missing)}' : ''}',
                style: TextStyle(
                  fontSize: 12,
                  color: short ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

final _filterDictionaryProvider = FutureProvider<Map<String, List<DictEntry>>>(
    (ref) => ref.watch(publicInfoServiceProvider).fetchDictionary());

final _programOptionsProvider = FutureProvider.autoDispose
    .family<ProgramOptions, (String, CourseKind, CourseFacet)>((ref, key) {
  final (account, kind, field) = key;
  final scope = ref.watch(sessionScopeProvider(account));
  return ProgramOptions.fetch(scope.client, kind, field);
});

/// The sheet owns scrolling; allow long labels and controls to wrap even on
/// a narrow phone. Keep filters accessible after an empty or failed query.
class _FilterBar extends ConsumerWidget {
  const _FilterBar({required this.state, required this.ctrl});
  final CoursesState state;
  final CoursesController ctrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final f = state.filters;
    final kind = state.kind;
    final theme = Theme.of(context);
    final local = <Widget>[];
    final official = <Widget>[];
    final errors = <Widget>[];
    var loading = false;
    var useLocalCategory = kind != CourseKind.xgxk || f.publicType != null;

    void menu(CourseFacet field, List<DictEntry>? options) {
      final value = f.official[field];
      if ((options == null || options.isEmpty) && value == null) return;
      official.add(_FacetMenu(
        label: field.label,
        value: value?.name,
        options: options ?? const [],
        onChanged: (v) => ctrl.setFilters(f.select(field, v)),
      ));
    }

    void loadError(String label, Object error, VoidCallback retry) {
      errors.add(NoticeStrip(
        margin: EdgeInsets.zero,
        icon: Icons.cloud_off_outlined,
        error: true,
        text: '$label：${error is AppError ? error.message : error}',
        action: TextButton(onPressed: retry, child: const Text('重试')),
      ));
    }

    if (!state.paged) {
      final params = ref.watch(sysParamsProvider).asData?.value.raw;
      final dict = ref.watch(_filterDictionaryProvider);
      loading = dict.isLoading;
      if (dict.hasError) {
        loadError('课程字典', dict.error!,
            () => ref.invalidate(_filterDictionaryProvider));
      }
      final data = dict.asData?.value;
      if (kind == CourseKind.fawkc ||
          (kind == CourseKind.fxkc && '${params?['displayAllFX']}' == '1')) {
        final grade = f.official[CourseFacet.grade]?.code;
        final college = f.official[CourseFacet.college]?.code;
        for (final field in const [
          CourseFacet.grade, CourseFacet.college, CourseFacet.major,
        ]) {
          if (field == CourseFacet.major && (grade == null || college == null)) {
            official.add(const Text('选好年级和院系后可选专业'));
            continue;
          }
          final provider = _programOptionsProvider((ctrl.accountId, kind, field));
          final result = ref.watch(provider);
          loading = loading || result.isLoading;
          if (result.hasError) {
            loadError(field.label, result.error!, () => ref.invalidate(provider));
          }
          final options = result.asData?.value;
          final entries = field == CourseFacet.major
              ? options?.majorsFor(grade!, college!)
              : options?.entries;
          menu(field, entries);
          if (entries != null && entries.isEmpty) {
            official.add(Text('暂无匹配的${field.label}'));
          }
        }
      }
      if (kind == CourseKind.xgxk) {
        final categories = data?['XGXKLB'];
        if (categories == null || categories.isEmpty) {
          useLocalCategory = !f.official.containsKey(CourseFacet.publicCategory);
        }
        if (!useLocalCategory) menu(CourseFacet.publicCategory, categories);
        if ('${params?['displayCourseSection']}' == '1') {
          menu(CourseFacet.section, data?['KCBK']);
        }
      } else {
        menu(CourseFacet.nature, data?['KCXZ']);
        if ('${params?['kclbNotDisplay']}' != '1') {
          menu(CourseFacet.type, data?['KCLB']);
        }
        if (kind == CourseKind.cxkc) {
          menu(CourseFacet.retake, const [
            DictEntry(code: '1', name: '缓考首修'),
            DictEntry(code: '2', name: '重修'),
          ]);
        }
      }
      local.addAll([
        FilterChip(
          label: const Text('无冲突'),
          selected: f.hideConflict,
          onSelected: (v) => ctrl.setFilters(f.copyWith(hideConflict: v)),
        ),
        FilterChip(
          label: const Text('有余量'),
          selected: f.onlyAvailable,
          onSelected: (v) => ctrl.setFilters(f.copyWith(onlyAvailable: v)),
        ),
      ]);
    }
    if (state.hasOnline || f.onlyOnline) {
      local.add(FilterChip(
        label: const Text('网课'),
        selected: f.onlyOnline,
        onSelected: (v) => ctrl.setFilters(f.copyWith(onlyOnline: v)),
      ));
    }
    void localMenu(String label, String? value, List<String> options,
        CourseFilters Function(String?) updated) {
      if (options.isEmpty && value == null) return;
      local.add(_FacetMenu(
        label: label,
        value: value,
        options: options.map((v) => DictEntry(code: v, name: v)),
        onChanged: (entry) => ctrl.setFilters(updated(entry?.code)),
      ));
    }

    if (useLocalCategory) {
      localMenu('通识类别', f.publicType, state.publicTypes,
          (v) => f.copyWith(publicType: v));
    }
    localMenu('开课单位', f.department, state.departments,
        (v) => f.copyWith(department: v));
    if (state.paged) {
      localMenu('学分类别', f.creditType, state.creditTypes,
          (v) => f.copyWith(creditType: v));
      localMenu('学分', f.credit, state.credits, (v) => f.copyWith(credit: v));
    }
    final rows = state.filteredRows;
    final classes = rows.fold<int>(0, (n, r) => n + r.teachingClasses.length);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('${rows.length} 门 · $classes 个教学班${state.paged ? '（本地）' : ''}',
                  style: theme.textTheme.titleSmall),
              TextButton.icon(
                icon: const Icon(Icons.clear, size: 18),
                label: const Text('清除筛选'),
                onPressed: f.isActive
                    ? () => ctrl.setFilters(const CourseFilters())
                    : null,
              ),
            ],
          ),
          if (loading || state.loading) const LinearProgressIndicator(minHeight: 2),
          if (state.error != null)
            NoticeStrip(
              margin: EdgeInsets.zero,
              icon: Icons.cloud_off_outlined,
              error: true,
              text: state.error!,
              action: TextButton(
                onPressed: ctrl.refreshCatalogOrCourses,
                child: const Text('重试'),
              ),
            ),
          if (official.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('选课系统筛选', style: theme.textTheme.labelLarge),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: official,
            ),
          ],
          ...errors,
          if (local.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('本地筛选', style: theme.textTheme.labelLarge),
            Wrap(spacing: 8, runSpacing: 4, children: local),
            if (!state.paged)
              Text(
                state.volunteerRound
                    ? '余量按第一志愿人数计算。冲突或余量未知的班不计入对应筛选结果。'
                    : '冲突或余量未知的班不计入对应筛选结果。',
                style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant),
              ),
          ],
        ],
      ),
    );
  }
}

/// Page controls for the whole-school catalogue.
class _Pager extends StatelessWidget {
  const _Pager({required this.state, required this.onPage});
  final CoursesState state;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surface,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: '上一页',
            onPressed: state.page > 0 ? () => onPage(state.page - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Text('第 ${state.page + 1} / ${state.pageCount} 页',
              style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          IconButton(
            tooltip: '下一页',
            onPressed: state.page + 1 < state.pageCount
                ? () => onPage(state.page + 1)
                : null,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}

/// A dropdown-style chip for a single-choice facet.
class _FacetMenu extends StatelessWidget {
  const _FacetMenu({
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final String label;
  final String? value;
  final Iterable<DictEntry> options;
  final ValueChanged<DictEntry?> onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<DictEntry>(
      tooltip: label,
      onSelected: (v) {
        if (context.mounted) onChanged(v.code.isEmpty ? null : v);
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: const DictEntry(code: '', name: ''),
          child: Text('全部$label'),
        ),
        const PopupMenuDivider(),
        for (final o in options)
          PopupMenuItem(value: o, child: Text(o.name)),
      ],
      child: Chip(
        avatar: Icon(value == null ? Icons.filter_list : Icons.check, size: 16),
        label: Text(value == null ? label : '$label · $value', softWrap: true),
        backgroundColor: value == null
            ? null
            : Theme.of(context).colorScheme.secondaryContainer,
      ),
    );
  }
}

/// 预选: pick the volunteer grade to file for [tc].
class _VolunteerGradePicker extends StatelessWidget {
  const _VolunteerGradePicker({required this.tc, required this.grades});
  final TeachingClass tc;
  final List<VolunteerGrade> grades;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(16),
        children: [
          Text('填报志愿', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text('${tc.courseName} ${tc.displayTitle}',
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
          const SizedBox(height: 12),
          for (final g in grades)
            ListTile(
              leading: CircleAvatar(
                radius: 16,
                backgroundColor: g.grade == '1'
                    ? scheme.primary
                    : scheme.surfaceContainerHighest,
                child: Text(g.grade,
                    style: TextStyle(
                        color: g.grade == '1'
                            ? scheme.onPrimary
                            : scheme.onSurface,
                        fontWeight: FontWeight.w700)),
              ),
              title: Text(g.name),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).pop(g.grade),
            ),
        ],
      ),
    );
  }
}

class TestClassPicker extends StatelessWidget {
  const TestClassPicker({super.key, required this.list});
  final List<Map<String, dynamic>> list;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(16),
        children: [
          Text('选择实验教学班', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          for (final item in list)
            ListTile(
              title: Text(
                  '${item['courseName'] ?? item['teachingClassName'] ?? '实验班'}'),
              subtitle: Text(
                  '${item['teacherName'] ?? ''}  ${item['teachingPlace'] ?? ''}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                final id = testTeachingClassIdFromRow(item);
                if (id != null) Navigator.of(context).pop(id);
              },
            ),
        ],
      ),
    );
  }
}

class TextbookPicker extends StatefulWidget {
  const TextbookPicker({
    super.key,
    required this.options,
    this.title = '教材',
    this.subtitle,
  });
  final List<TextbookOption> options;
  final String title;
  final String? subtitle;

  @override
  State<TextbookPicker> createState() => _TextbookPickerState();
}

class _TextbookPickerState extends State<TextbookPicker> {
  late List<bool> _ordered;
  late List<String> _reasonCodes;

  @override
  void initState() {
    super.initState();
    _ordered = List.generate(
        widget.options.length, (i) => widget.options[i].orderable);
    _reasonCodes = List.generate(widget.options.length, (_) => '');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
          left: 16,
          right: 16,
        ),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
            if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                widget.subtitle!,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
              ),
            ],
            const SizedBox(height: 12),
            Expanded(
              child: ListView.builder(
                itemCount: widget.options.length,
                itemBuilder: (context, i) {
                  final book = widget.options[i];
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CheckboxListTile(
                        title: Text(book.bookName),
                        subtitle: Text([
                          if (book.author.isNotEmpty) book.author,
                          if (book.isbn.isNotEmpty) 'ISBN ${book.isbn}',
                          if (book.press.isNotEmpty) book.press,
                          if (book.price.isNotEmpty) '¥${book.price}',
                        ].join('  ')),
                        value: _ordered[i],
                        enabled: book.orderable,
                        onChanged: book.orderable
                            ? (value) => setState(() {
                                  _ordered[i] = value ?? true;
                                  if (!_ordered[i] &&
                                      _reasonCodes[i].isEmpty &&
                                      book.reasonCodes.isNotEmpty) {
                                    _reasonCodes[i] =
                                        book.reasonCodes.first.code;
                                  }
                                })
                            : null,
                      ),
                      if (book.orderable &&
                          !_ordered[i] &&
                          book.reasonCodes.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(
                              left: 16, right: 16, bottom: 8),
                          child: DropdownButtonFormField<String>(
                            initialValue: _reasonCodes[i].isNotEmpty
                                ? _reasonCodes[i]
                                : null,
                            decoration: const InputDecoration(
                              labelText: '不订购原因',
                              isDense: true,
                            ),
                            items: book.reasonCodes
                                .map((reason) => DropdownMenuItem(
                                      value: reason.code,
                                      child: Text(reason.name),
                                    ))
                                .toList(),
                            onChanged: (value) =>
                                setState(() => _reasonCodes[i] = value ?? ''),
                          ),
                        ),
                      if (!book.orderable)
                        Padding(
                          padding: const EdgeInsets.only(left: 72, bottom: 8),
                          child: Text(
                            '不可订购',
                            style: TextStyle(
                                color: scheme.onSurfaceVariant, fontSize: 13),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: FilledButton(
                onPressed: _confirm,
                child: const Text('确定'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _confirm() {
    final choices = <BookChoice>[];
    for (var i = 0; i < widget.options.length; i++) {
      final book = widget.options[i];
      if (!book.orderable) continue;
      if (_ordered[i]) {
        choices.add(BookChoice(bookCode: book.bookCode, order: true));
      } else {
        final reason = _reasonCodes[i].trim();
        if (reason.isEmpty || reason == '***') {
          showToast(context, '请选择「${book.bookName}」的不订购原因', success: false);
          return;
        }
        choices.add(BookChoice(
          bookCode: book.bookCode,
          order: false,
          reasonCode: reason,
        ));
      }
    }
    final jcxx = buildBookSelection(choices);
    Navigator.pop(context, TextbookSelection(jcxx, choices));
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off,
                size: 48, color: Theme.of(context).colorScheme.error),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
