/// 我的: 已选课程 (with textbook actions), 课表, 落选课程, 退选日志.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/academic_calendar_providers.dart';
import '../app/providers.dart';
import '../core/constants.dart';
import '../core/errors.dart';
import '../data/academic_calendar.dart';
import '../data/enroll_service.dart';
import '../data/models.dart';
import '../data/notifications.dart';
import '../data/param_builders.dart';
import 'academic_calendar_dialog.dart';
import 'courses_page.dart';
import 'layout.dart';
import 'teaching_class_detail.dart';
import 'textbook_page.dart';
import 'weekly_timetable.dart';
import 'widgets.dart';
import 'widgets/glass.dart';

/// Loads selected courses for the shown account.
final selectedCoursesProvider =
    FutureProvider.autoDispose<List<TeachingClass>>((ref) async {
  ref.watch(currentSelectionRevisionProvider);
  final (studentCode, batchCode, volunteerRound) = ref.watch(
    sessionProvider.select(
      (s) => (
        s.student?.studentCode,
        s.activeBatch?.code,
        s.activeBatch?.isVolunteerRound ?? false,
      ),
    ),
  );
  if (studentCode == null ||
      studentCode.isEmpty ||
      batchCode == null ||
      batchCode.isEmpty) {
    return const [];
  }
  return ref.read(courseServiceProvider).fetchSelected(
    studentCode: studentCode,
    batchCode: batchCode,
    volunteerRound: volunteerRound,
  );
});

/// Loads the full schedule (arranged + unarranged).
final scheduleProvider = FutureProvider.autoDispose<List<ScheduleEntry>>((
  ref,
) async {
  ref.watch(currentSelectionRevisionProvider);
  final (studentCode, batchCode) = ref.watch(
    sessionProvider.select((s) => (s.student?.studentCode, s.activeBatch?.code)),
  );
  if (studentCode == null ||
      studentCode.isEmpty ||
      batchCode == null ||
      batchCode.isEmpty) {
    return const [];
  }
  final course = ref.read(courseServiceProvider);
  final results = await Future.wait([
    course.fetchSchedule(studentCode: studentCode, batchCode: batchCode),
    course.fetchUnarranged(studentCode: studentCode, batchCode: batchCode),
  ]);
  return [...results[0], ...results[1]];
});

/// The whole 落选 list (isRead=1), as the official sidebar shows it.
final unsuccessfulProvider =
    FutureProvider.autoDispose<List<UnsuccessfulEntry>>((ref) async {
  ref.watch(currentSelectionRevisionProvider);
  final (studentCode, batchCode) = ref.watch(
    sessionProvider.select((s) => (s.student?.studentCode, s.activeBatch?.code)),
  );
  if (studentCode == null ||
      studentCode.isEmpty ||
      batchCode == null ||
      batchCode.isEmpty) {
    return const [];
  }
  return ref.read(courseServiceProvider).fetchUnsuccessful(
    studentCode: studentCode,
    batchCode: batchCode,
    isRead: true,
  );
});

final returnResultsProvider = FutureProvider.autoDispose<List<DropLogEntry>>((
  ref,
) async {
  ref.watch(currentSelectionRevisionProvider);
  final (studentCode, batchCode) = ref.watch(
    sessionProvider.select((s) => (s.student?.studentCode, s.activeBatch?.code)),
  );
  if (studentCode == null ||
      studentCode.isEmpty ||
      batchCode == null ||
      batchCode.isEmpty) {
    return const [];
  }
  return ref.read(courseServiceProvider).fetchReturnResults(
    studentCode: studentCode,
    batchCode: batchCode,
  );
});

class SelectedPage extends ConsumerWidget {
  const SelectedPage({super.key});

  void _showTextbooks(BuildContext context, WidgetRef ref, List<TeachingClass> list) {
    final session = ref.read(sessionProvider);
    final student = session.student?.studentCode;
    final batch = session.activeBatch;
    if (student == null || batch == null) return;
    final account = ref.read(activeAccountIdProvider);
    final service = ref.read(courseServiceProvider);
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Consumer(builder: (context, ref, _) {
        if (ref.watch(activeAccountIdProvider) != account ||
            ref.watch(selectedCoursesProvider).asData?.value != list) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('已选课程已更新，请返回重新打开教材清单。')),
          );
        }
        return TextbookPage(
          classes: list,
          fetch: (id) => service.fetchClassTextbooks(
            studentCode: student,
            batchCode: batch.code,
            teachingClassId: id,
          ),
        );
      }),
    ));
  }

  Future<void> _refreshAll(WidgetRef ref) async {
    final refreshes = <Future<Object?>>[
      ref.refresh(selectedCoursesProvider.future),
      ref.refresh(scheduleProvider.future),
      ref.refresh(unsuccessfulProvider.future),
      ref.refresh(returnResultsProvider.future),
    ];
    await Future.wait<void>([
      for (final f in refreshes) f.then<void>((_) {}, onError: (Object _) {}),
    ]);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedAsync = ref.watch(selectedCoursesProvider);
    final batch = ref.watch(sessionProvider.select((s) => s.activeBatch));
    final scheduleAsync = ref.watch(scheduleProvider);
    final unsuccessfulAsync = ref.watch(unsuccessfulProvider);
    final returnAsync = ref.watch(returnResultsProvider);
    final volunteer = batch?.isVolunteerRound == true;

    final items = <Widget>[
      _SectionHeader(
        icon: Icons.checklist,
        title: volunteer ? '已填报志愿' : '已选课程',
        action: !volunteer && selectedAsync.asData?.value.isNotEmpty == true
            ? TextButton.icon(
                onPressed: () => _showTextbooks(context, ref, selectedAsync.requireValue),
                icon: const Icon(Icons.menu_book_outlined, size: 18),
                label: const Text('教材清单'),
              )
            : null,
        onRefresh: () => _refreshAll(ref),
      ),
    ];

    selectedAsync.when(
      skipLoadingOnRefresh: false,
      loading: () =>
          items.add(const Center(child: CircularProgressIndicator())),
      error: (e, _) => items.add(
          EmptyState(icon: Icons.cloud_off, title: '加载失败', subtitle: '$e')),
      data: (list) {
        if (list.isEmpty) {
          items.add(EmptyState(
            icon: Icons.checklist,
            title: volunteer ? '还没有填报志愿' : '还没有已选课程',
          ));
        } else {
          final summary = volunteer
              ? '${list.length} 项志愿 · 普通课按课程调序，通识课统一调序。预选不代表选课成功。'
              : '${list.length} 门，共 ${formatCredit(list.fold<double>(
                  0, (n, tc) => n + (double.tryParse(tc.credit) ?? 0)))} 学分';
          items.add(Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              summary,
              style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ));
          items.add(AdaptiveGrid(
            minColumnWidth: 400,
            maxColumns: 3,
            spacing: 10,
            runSpacing: 10,
            children: [
              for (var i = 0; i < list.length; i++)
                _SelectedCard(key: ObjectKey(list[i]), list: list, index: i),
            ],
          ));
          items.add(const SizedBox(height: 10));
        }
      },
    );

    items.add(const SizedBox(height: 12));
    items.add(_SectionHeader(
      icon: Icons.calendar_month,
      title: '课表',
      onRefresh: () => ref.invalidate(scheduleProvider),
    ));
    scheduleAsync.when(
      loading: () =>
          items.add(const Center(child: CircularProgressIndicator())),
      error: (e, _) => items.add(
          EmptyState(icon: Icons.cloud_off, title: '课表加载失败', subtitle: '$e')),
      data: (list) {
        if (list.isEmpty) {
          items.add(
              const EmptyState(icon: Icons.calendar_month, title: '还没有课表'));
        } else {
          if (batch != null) {
            final term = AcademicTerm.fromBatch(batch);
            final scope = (
              origin: ref.read(storageProvider).origin(),
              termId: term.id,
            );
            final calendar = ref.watch(academicCalendarProvider(scope));
            final today = ref.watch(schoolDateProvider);
            items.add(WeeklyTimetable(
              entries: list,
              term: term,
              calendar: calendar,
              today: today,
              onCalibrate: () async {
                final result = await showDialog<AcademicCalendar>(
                  context: context,
                  builder: (_) => AcademicCalendarDialog(
                      term: term, today: today, calendar: calendar),
                );
                if (result != null && context.mounted) {
                  await ref
                      .read(academicCalendarProvider(scope).notifier)
                      .save(result);
                }
              },
            ));
          }
          items.add(const SizedBox(height: 8));
        }
      },
    );

    void section(String title, IconData icon, VoidCallback onRefresh,
        AsyncValue<List<Object>> async, Widget Function(List<Object>) body) {
      async.when(
        loading: () {
          items.add(const SizedBox(height: 12));
          items.add(
              _SectionHeader(icon: icon, title: title, onRefresh: onRefresh));
          items.add(const Center(child: CircularProgressIndicator()));
        },
        error: (e, _) {
          items.add(const SizedBox(height: 12));
          items.add(
              _SectionHeader(icon: icon, title: title, onRefresh: onRefresh));
          items.add(
              EmptyState(icon: Icons.cloud_off, title: '加载失败', subtitle: '$e'));
        },
        data: (list) {
          if (list.isEmpty) return;
          items.add(const SizedBox(height: 12));
          items.add(
              _SectionHeader(icon: icon, title: title, onRefresh: onRefresh));
          items.add(body(list));
          items.add(const SizedBox(height: 8));
        },
      );
    }

    section(
      '落选课程',
      Icons.error_outline,
      () => ref.invalidate(unsuccessfulProvider),
      unsuccessfulAsync,
      (list) => AdaptiveGrid(
        minColumnWidth: 360,
        maxColumns: 3,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final e in list.cast<UnsuccessfulEntry>())
            _UnsuccessfulCard(entry: e)
        ],
      ),
    );
    section(
      '退选记录',
      Icons.history,
      () => ref.invalidate(returnResultsProvider),
      returnAsync,
      (list) => AdaptiveGrid(
        minColumnWidth: 340,
        maxColumns: 3,
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final e in list.cast<DropLogEntry>()) _LogCard(entry: e)
        ],
      ),
    );

    return RefreshIndicator(
      onRefresh: () => _refreshAll(ref),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: items,
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.icon,
    required this.title,
    required this.onRefresh,
    this.action,
  });

  final IconData icon;
  final String title;
  final VoidCallback onRefresh;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(
            title,
            style: Theme.of(context)
                .textTheme
                .titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          )),
          ?action,
          IconButton(
            onPressed: onRefresh,
            icon: const Icon(Icons.refresh, size: 20),
            tooltip: '刷新',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

enum _Action { exchange, drop, order, cancel, books }

// studentstatus.do identifies only the student. Serialize changes even across
// cards, and keep the lock when switching away and back during a submission.
final _selectedActionProvider =
    StateProvider.family<({String id, bool submitting})?, String>(
  (ref, accountId) => null,
);

class _SelectedCard extends ConsumerStatefulWidget {
  const _SelectedCard({
    super.key,
    required this.list,
    required this.index,
  });
  final List<TeachingClass> list;
  final int index;
  TeachingClass get tc => list[index];

  @override
  ConsumerState<_SelectedCard> createState() => _SelectedCardState();
}

class _SelectedCardState extends ConsumerState<_SelectedCard> {
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tc = widget.tc;
    final batch = ref.watch(sessionProvider.select((s) => s.activeBatch));
    final volunteer = batch?.isVolunteerRound == true;
    final account = ref.watch(activeAccountIdProvider);
    final active = account == null
        ? null
        : ref.watch(_selectedActionProvider(account));
    final busy = active != null || account == null || tc.teachingClassId.isEmpty;
    final submitting =
        active != null && active.id == tc.teachingClassId && active.submitting;
    final up = volunteer
        ? VolunteerExchange.adjacent(widget.list, widget.index, up: true)
        : null;
    final down = volunteer
        ? VolunteerExchange.adjacent(widget.list, widget.index, up: false)
        : null;
    // The server marks selections from other rounds canDelete="0", and a
    // 选后不可退 round (tacticCode 02) disables dropping altogether.
    final roundAllows = batch?.allowsDrop ?? true;
    final canDrop = tc.canDelete && roundAllows;
    final dropHint = !roundAllows
        ? '本轮次选后不可退'
        : !tc.canDelete
            ? '非本轮次所选'
            : null;
    // Textbook buttons follow the official 已选课程 panel: 订购 when the round
    // allows ordering and the class has textbooks; 退订 when the round allows
    // cancelling and there is something ordered.
    final canOrderBook = (batch?.canSelectBook ?? false) && tc.hasBook;
    final canCancelBook = (batch?.canDeleteBook ?? false) &&
        (tc.hasBook || tc.needBook == '1' || tc.needBook == '5');
    final meta = [
      if (tc.courseNumber.isNotEmpty) tc.courseNumber,
      if (tc.volunteerGroup?.kind == CourseKind.xgxk) '通识志愿',
      if (tc.credit.isNotEmpty) '${tc.credit} 学分',
      if (tc.hours.isNotEmpty) '${tc.hours} 学时',
      if (tc.courseTypeName.isNotEmpty) tc.courseTypeName,
      if (tc.publicCourseType.isNotEmpty) tc.publicCourseType,
      if (tc.hasBook) '教材${tc.textbookStateLabel}',
    ].join('  ');
    final placeText = tc.teachingPlace.isNotEmpty
        ? tc.teachingPlace
        : tc.onlinePlatform.isNotEmpty
        ? '${tc.onlinePlatform} 网课'
        : '';
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tc.courseName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
              StatusPill(
                label: volunteer && tc.heldVolunteerGrade.isNotEmpty
                    ? '第${tc.heldVolunteerGrade}志愿'
                    : '已选',
                color: scheme.primary,
                icon: volunteer ? Icons.format_list_numbered : Icons.check,
              ),
            ],
          ),
          const SizedBox(height: 4),
          if (tc.displayTitle.isNotEmpty)
            Text(
              tc.displayTitle,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
            ),
          if (placeText.isNotEmpty)
            Text(
              placeText,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          if (meta.isNotEmpty)
            Text(
              meta,
              style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
            ),
          if (tc.linkedExperiment case final lab?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '配套实验：${lab.displayTitle} ${lab.teachingPlace}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          if (tc.isConflict && tc.conflictDesc.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                tc.conflictDesc,
                style: TextStyle(color: scheme.error, fontSize: 12),
              ),
            ),
          if (volunteer && tc.hasCapacityInfo) ...[
            const SizedBox(height: 10),
            CapacityBar(
              selected: tc.firstVolunteers,
              capacity: tc.classCapacity,
              label: '第一志愿',
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.end,
            children: [
              if (up != null || down != null)
                for (final move in [up, down])
                  if (move != null)
                    FilledButton.tonalIcon(
                      onPressed: busy
                          ? null
                          : () => _run(_Action.exchange, exchange: move),
                      icon: Icon(move == up ? Icons.arrow_upward : Icons.arrow_downward,
                          size: 18),
                      label: Text(move == up ? '上移' : '下移'),
                    ),
              TextButton(
                onPressed: () => showTeachingClassDetail(context, tc),
                child: const Text('课程详情'),
              ),
              if (tc.hasBook || canCancelBook)
                TextButton(
                  onPressed: busy ? null : () => _run(_Action.books),
                  child: const Text('教材信息'),
                ),
              if (canOrderBook)
                OutlinedButton(
                  onPressed: busy ? null : () => _run(_Action.order),
                  child: const Text('订购教材'),
                ),
              if (canCancelBook)
                OutlinedButton(
                  onPressed: busy ? null : () => _run(_Action.cancel),
                  child: const Text('退订教材'),
                ),
              Tooltip(
                message: dropHint ?? '',
                child: OutlinedButton.icon(
                  onPressed: busy || !canDrop ? null : () => _run(_Action.drop),
                  icon: Icon(
                    Icons.remove_circle_outline,
                    size: 18,
                    color: canDrop ? scheme.error : null,
                  ),
                  label: Text(
                    canDrop ? '退选' : (dropHint ?? '不可退'),
                    style: TextStyle(color: canDrop ? scheme.error : null),
                  ),
                ),
              ),
            ],
          ),
          if (submitting)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(semanticsLabel: '处理中'),
            ),
        ],
      ),
    );
  }

  Future<void> _run(_Action action, {VolunteerExchange? exchange}) async {
    final account = ref.read(activeAccountIdProvider);
    final session = ref.read(sessionProvider);
    final student = session.student;
    final batch = session.activeBatch;
    if (account == null ||
        student == null ||
        batch == null ||
        session.phase != AuthPhase.loggedIn) {
      return;
    }
    final lock = ref.read(_selectedActionProvider(account).notifier);
    if (lock.state != null) return;
    final tc = widget.tc;
    final container = ProviderScope.containerOf(context, listen: false);
    final scope = ref.read(currentScopeProvider);
    final studentCode = student.studentCode;
    final classId = tc.teachingClassId;
    final list = widget.list;

    // A confirmation belongs to this exact account, round and list snapshot.
    bool stillCurrent() =>
        mounted &&
        ref.read(activeAccountIdProvider) == account &&
        ref.read(sessionProvider).phase == AuthPhase.loggedIn &&
        ref.read(sessionProvider).activeBatch == batch &&
        ref.read(sessionProvider).student?.studentCode == studentCode &&
        ref.read(selectedCoursesProvider).asData?.value == list &&
        ref.read(currentScopeProvider) == scope;

    if (!stillCurrent()) return;
    final readingBooks = action == _Action.books ||
        action == _Action.order ||
        action == _Action.cancel;
    lock.state = (id: classId, submitting: readingBooks);
    var submitted = false;
    try {
      if (action == _Action.books) {
        final books = await scope.course.fetchTextbookOptions(
          studentCode: studentCode,
          batchCode: batch.code,
          teachingClassId: classId,
        );
        lock.state = (id: classId, submitting: false);
        if (stillCurrent()) await _showBooks(books);
        return;
      }
      if (!batch.canSelect) {
        showToast(
          context,
          batch.noSelectReason.isEmpty ? '当前轮次不可操作' : batch.noSelectReason,
          success: false,
        );
        return;
      }

      final cancel = action == _Action.cancel;
      _BookChange? books;
      final title = switch (action) {
        _Action.exchange => '调整志愿顺序',
        _Action.drop => '退选',
        _Action.order => '订购教材',
        _Action.cancel => '退订教材',
        _Action.books => '教材信息',
      };
      String describe(TeachingClass row) =>
          '${row.courseName} ${row.displayTitle.isEmpty ? row.teachingClassId : row.displayTitle}';
      var details = describe(tc);
      if (exchange != null) {
        final other = exchange.neighbour;
        details = '$details\n第${tc.heldVolunteerGrade}志愿 → 第${other.heldVolunteerGrade}志愿'
            '\n\n${describe(other)}\n第${other.heldVolunteerGrade}志愿 → 第${tc.heldVolunteerGrade}志愿';
      } else if (action == _Action.order || cancel) {
        final options = await fetchAnnotatedTextbookOptions(
          course: scope.course,
          info: scope.info,
          studentCode: studentCode,
          batchCode: batch.code,
          teachingClassId: classId,
        );
        if (!stillCurrent()) return;
        lock.state = (id: classId, submitting: false);
        books = await _pickBooks(options, cancel: cancel);
        if (books == null || !stillCurrent()) return;
        details += '\n\n${books.review}';
      } else if (tc.linkedExperiment case final lab?) {
        details += '\n配套实验：${describe(lab)}';
      }

      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text('${student.name} · ${batch.name}\n\n$details'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(exchange != null ? '确认交换' : '确认$title'),
            ),
          ],
        ),
      );
      if (ok != true || !stillCurrent()) return;
      lock.state = (id: classId, submitting: true);
      final open = await scope.auth.isBatchOpen(batch.code);
      if (!mounted || !stillCurrent()) return;
      if (!open) {
        showToast(context, '轮次未开放，未提交$title', success: false);
        return;
      }

      submitted = true;
      final EnrollOutcome outcome;
      if (exchange != null) {
        outcome = await scope.enroll.exchangeVolunteer(
          exchange: exchange,
          studentCode: studentCode,
          batchCode: batch.code,
        );
      } else if (action == _Action.drop) {
        outcome = await scope.enroll.dropCourse(
          teachingClassId: classId,
          studentCode: studentCode,
          batchCode: batch.code,
        );
        if (outcome.success) {
          NotificationService.instance.dropped(
            courseName: tc.courseName,
            className: tc.displayTitle,
          );
        }
      } else {
        final change = books!;
        final res = change.orderAll
            ? await scope.course.orderTextbooks(
                studentCode: studentCode,
                batchCode: batch.code,
                teachingClassId: classId,
              )
            : await scope.course.modifyTextbooks(
                studentCode: studentCode,
                batchCode: batch.code,
                teachingClassId: classId,
                jcxx: change.jcxx,
                cancel: cancel,
              );
        outcome = EnrollOutcome(
          success: res.ok,
          code: res.code,
          message: res.ok ? '$title成功' : (res.msg.isEmpty ? '$title失败' : res.msg),
        );
      }
      if (mounted && stillCurrent()) {
        showToast(context, outcome.message,
            success: outcome.pending ? null : outcome.success);
      }
    } on AppError catch (error) {
      if (mounted && stillCurrent()) {
        showToast(context, submitted
            ? '${error.message}，请刷新核对结果，勿重复提交'
            : error.message, success: false);
      }
    } finally {
      // Refresh the originating account even if it is no longer visible.
      // Rejected and ambiguous writes also need authoritative server state.
      if (submitted) {
        container.read(selectionDataRevisionProvider(account).notifier).state++;
      }
      lock.state = null;
    }
  }

  Future<void> _showBooks(List<TextbookOption> options) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('教材信息'),
      content: SelectableText(options.isEmpty
          ? '该教学班暂无教材信息'
          : options.map((o) => [
              '${o.bookName} · ${o.ordered ? '已订购' : '未订购'}',
              if (o.author.isNotEmpty) o.author,
              if (o.isbn.isNotEmpty) 'ISBN ${o.isbn}',
              if (o.press.isNotEmpty) o.press,
              if (o.price.isNotEmpty) '¥${o.price}',
            ].join('\n')).join('\n\n')),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  Future<_BookChange?> _pickBooks(
    List<TextbookOption> all, {
    required bool cancel,
  }) async {
    final options = [
      for (final o in all)
        if (o.ordered == cancel && o.orderable) o,
    ];
    if (options.isEmpty) {
      showToast(context, cancel ? '没有可退订的教材' : '没有可新增订购的教材');
      return null;
    }
    final selection = await showAdaptiveSheet<TextbookSelection>(
      context,
      scrollControlled: true,
      builder: (context) => TextbookPicker(
        options: options,
        title: cancel ? '退订教材' : '订购教材',
        subtitle: cancel
            ? '取消勾选要退订的教材，并选择不订购原因'
            : '勾选需要订购的教材。已订购的教材保持不变。',
      ),
    );
    if (!mounted || selection == null) return null;
    if (!selection.choices.any((c) => c.order != cancel)) {
      showToast(context, cancel ? '没有选择要退订的教材' : '没有选择要订购的教材');
      return null;
    }
    // selectedvolunteer.js sends every decision for czlx=1 (including prior
    // orders), but only the declined codes and reasons for czlx=0.
    final chosen = {for (final c in selection.choices) c.bookCode: c};
    final choices = <BookChoice>[];
    final review = <String>[];
    for (final book in all) {
      if (!cancel && book.ordered) {
        choices.add(BookChoice(bookCode: book.bookCode, order: true));
        continue;
      }
      final choice = chosen[book.bookCode];
      if (choice == null || (cancel && choice.order)) continue;
      choices.add(choice);
      if (choice.order) {
        review.add('订购《${book.bookName}》');
      } else {
        final reason = book.reasonCodes
            .firstWhere((r) => r.code == choice.reasonCode);
        review.add('${cancel ? '退订' : '不订购'}《${book.bookName}》：${reason.name}');
      }
    }
    return (
      review: review.join('\n'),
      orderAll: !cancel &&
          selection.choices.length == all.length &&
          selection.choices.every((c) => c.order),
      jcxx: buildBookSelection(choices),
    );
  }
}

typedef _BookChange = ({String review, bool orderAll, String jcxx});

class _UnsuccessfulCard extends StatelessWidget {
  const _UnsuccessfulCard({required this.entry});
  final UnsuccessfulEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final e = entry;
    return GlassCard(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.displayTitle,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (e.teacherName.isNotEmpty) e.teacherName,
                    if (e.time.length >= 10) e.time.substring(0, 10),
                    if (e.credit.isNotEmpty) '${e.credit} 学分',
                  ].join('  '),
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          StatusPill(
            label: e.reason.isEmpty ? '落选' : e.reason,
            color: scheme.error,
          ),
        ],
      ),
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({required this.entry});
  final DropLogEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final e = entry;
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${e.courseName}${e.courseIndex.isNotEmpty ? '[${e.courseIndex}]' : ''}',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
          ),
          const SizedBox(height: 2),
          Text(
            [
              if (e.teacherName.isNotEmpty) e.teacherName,
              if (e.deleteOperateTypeName.isNotEmpty) e.deleteOperateTypeName,
              e.deleteOperateTime,
            ].where((s) => s.isNotEmpty).join('  '),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
