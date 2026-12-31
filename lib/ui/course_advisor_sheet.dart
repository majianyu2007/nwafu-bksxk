import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/degree_providers.dart';
import '../app/edu_providers.dart';
import '../app/providers.dart';
import '../core/constants.dart';
import '../data/academic_calendar.dart';
import '../data/course_advisor.dart';
import '../data/degree_audit.dart';
import '../data/models.dart';
import 'courses_controller.dart';
import 'home_page.dart' show creditInfoProvider;
import 'layout.dart';
import 'selected_page.dart' show selectedCoursesProvider;
import 'semester_advisor.dart';

final _trailingZeroes = RegExp(r'\.?0+$');
String creditText(double value) =>
    value.toStringAsFixed(2).replaceFirst(_trailingZeroes, '');

String _date(DateTime date) => '${date.year}-${date.month}-${date.day}';

typedef _Scope = ({
  String account,
  String student,
  String batch,
  String term,
  String campus,
  bool volunteer,
});

final _scopeProvider = Provider.autoDispose<_Scope?>((ref) {
  final id = ref.watch(activeAccountIdProvider);
  final student = ref.watch(
    sessionProvider.select((s) => s.student?.studentCode),
  );
  final batch = ref.watch(sessionProvider.select((s) => s.activeBatch));
  if (id == null || student == null || student.isEmpty || batch == null) {
    return null;
  }
  return (
    account: id,
    student: student,
    batch: batch.code,
    term: AcademicTerm.fromBatch(batch).id,
    campus: ref.watch(sessionProvider.select((s) => s.student?.campus ?? '')),
    volunteer: batch.isVolunteerRound,
  );
});

/// The academic session is independent of the tab shown in course selection.
/// Never even subscribe to another student's cached audit or grade book.
final _matchedProvider = Provider.autoDispose<bool>((ref) {
  final student = ref.watch(_scopeProvider)?.student;
  final edu = ref.watch(eduSessionProvider);
  return edu.signedIn && sameStudent(student, edu.account?.username);
});

final _publicGapsProvider = Provider.autoDispose<List<PublicCreditGap>>((ref) {
  final info = ref.watch(creditInfoProvider);
  if (info.isLoading || info.hasError) return const [];
  return [for (final r in info.requireValue.requirements) PublicCreditGap(r)];
});

/// Builds the browser's existing teaching-class controls, never a second
/// enrollment path.
typedef CandidateBuilder = Widget Function(CourseRow row, TeachingClass tc);

class CourseAdvisorButton extends ConsumerWidget {
  const CourseAdvisorButton({
    super.key,
    required this.kind,
    required this.classBuilder,
    required this.onKind,
    this.compact = false,
  });

  final bool compact;

  final CourseKind kind;
  final CandidateBuilder classBuilder;
  final void Function(CourseKind, {String? courseCode}) onKind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(_scopeProvider);
    if (scope == null) return const SizedBox.shrink();
    final audit = ref.watch(_matchedProvider)
        ? ref.watch(degreeProvider.select((s) => s.audit))
        : null;
    final plan = planFor(audit?.plans ?? const [], kind);
    final public = kind == CourseKind.xgxk
        ? ref
              .watch(_publicGapsProvider)
              .where((g) => (g.missing ?? 0) > 0)
              .length
        : 0;
    final count = public > 0
        ? public
        : plan == null
        ? 0
        : planGaps(plan).length;
    Future<void> open() async {
      FocusScope.of(context).unfocus();
      if (ref.read(_matchedProvider)) {
        if (audit == null) ref.read(degreeProvider.notifier).sync();
        if (ref.read(gradesProvider).book == null) {
          ref.read(gradesProvider.notifier).sync();
        }
      }
      final next = await showAdaptiveSheet<({CourseKind kind, String? code})>(
        context,
        maxWidth: 800,
        scrollControlled: true,
        builder: (_) =>
            _AdvisorSheet(scope: scope, kind: kind, classBuilder: classBuilder),
      );
      if (next != null &&
          context.mounted &&
          ref.read(_scopeProvider) == scope &&
          ref.read(coursesOfProvider(scope.account)).kind == kind &&
          (next.code == null || ref.read(_matchedProvider))) {
        onKind(next.kind, courseCode: next.code);
      }
    }

    final label = count > 0 ? '选课推荐 · $count 项缺口' : '选课推荐';
    if (compact) {
      return TextButton(onPressed: open, child: const Text('推荐'));
    }
    return TextButton.icon(
      onPressed: open,
      icon: const Icon(Icons.school_outlined, size: 20),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}

class _AdvisorSheet extends ConsumerWidget {
  const _AdvisorSheet({
    required this.scope,
    required this.kind,
    required this.classBuilder,
  });
  final _Scope scope;
  final CourseKind kind;
  final CandidateBuilder classBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(_scopeProvider) != scope ||
        ref.watch(coursesOfProvider(scope.account).select((s) => s.kind)) !=
            kind) {
      return const SafeArea(
        child: ListTile(
          title: Text('账号、轮次或课程类别已切换，请重新查看'),
          trailing: CloseButton(),
        ),
      );
    }
    final matched = ref.watch(_matchedProvider);
    final plan = matched
        ? planFor(ref.watch(degreeProvider).audit?.plans ?? const [], kind)
        : null;
    final credit = _CreditAdvice(
      scope: scope,
      kind: kind,
      classBuilder: classBuilder,
    );
    return SafeArea(
      child: DefaultTabController(
        length: plan == null ? 1 : 2,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: plan == null
                      ? Padding(
                          padding: const EdgeInsets.only(left: 20),
                          child: Text(
                            '学分缺口与推荐',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        )
                      : const TabBar(
                          tabs: [
                            Tab(text: '学期推荐'),
                            Tab(text: '学分缺口'),
                          ],
                        ),
                ),
                const CloseButton(),
              ],
            ),
            Flexible(
              child: plan == null
                  ? credit
                  : TabBarView(
                      children: [
                        SemesterAdvisor(
                          key: ValueKey((scope, plan.id)),
                          plan: plan,
                          kind: kind,
                          onOpen: (category, code) => Navigator.pop(context, (
                            kind: category,
                            code: code,
                          )),
                        ),
                        credit,
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CreditAdvice extends ConsumerWidget {
  const _CreditAdvice({
    required this.scope,
    required this.kind,
    required this.classBuilder,
  });
  final _Scope scope;
  final CourseKind kind;
  final CandidateBuilder classBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final courses = ref.watch(coursesOfProvider(scope.account));
    final matched = ref.watch(_matchedProvider);
    final degree = matched ? ref.watch(degreeProvider) : null;
    final grades = matched ? ref.watch(gradesProvider) : null;
    final audit = degree?.audit;
    final plan = planFor(audit?.plans ?? const [], kind);
    final publicGaps = kind == CourseKind.fxkc
        ? const <PublicCreditGap>[]
        : ref.watch(_publicGapsProvider);
    final credit = kind == CourseKind.fxkc
        ? null
        : ref.watch(creditInfoProvider);
    final selected = ref.watch(selectedCoursesProvider);
    final batch = ref.watch(sessionProvider.select((s) => s.activeBatch))!;
    final loading =
        courses.loading && !courses.paged ||
        selected.isLoading ||
        (credit?.isLoading ?? false);
    final stale =
        !courses.paged && (courses.cachedAt != null || courses.error != null);
    final suggestions = loading || stale || selected.hasError
        ? const <CourseSuggestion>[]
        : suggestCourses(
            kind: kind,
            batchCode: scope.batch,
            volunteerRound: scope.volunteer,
            rows: courses.filteredRows,
            selected: selected.requireValue,
            publicGaps: publicGaps,
            grades: grades?.book?.records ?? const [],
            plan: plan,
          );
    final syncing = (degree?.loading ?? false) || (grades?.loading ?? false);
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final alternateKinds = [
      for (final k in [CourseKind.fankc, CourseKind.xgxk, CourseKind.fxkc])
        if (k != kind && batch.showsKind(k)) k,
    ];
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (plan != null || publicGaps.isNotEmpty)
          _GapSummary(
            plan: plan,
            publicGaps: publicGaps,
            publicFirst: kind == CourseKind.xgxk,
          ),
        if (!matched)
          Text('未登录与选课学号一致的统一身份账号，未使用培养方案和成绩。请自行核对已修课程。', style: note)
        else ...[
          if (plan == null)
            Text(
              audit == null
                  ? '同步学业进度以查看培养方案缺口。'
                  : '未找到唯一的${kind == CourseKind.fxkc ? '辅修' : '主修'}方案，请到学业进度核对。',
            ),
          if (grades?.book == null) const Text('尚未同步成绩，无法排除已修课程。'),
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (audit != null)
                Text('学业同步 ${_date(audit.syncedAt)}', style: note),
              if (grades?.book != null)
                Text('成绩同步 ${_date(grades!.book!.syncedAt)}', style: note),
              TextButton.icon(
                icon: const Icon(Icons.sync, size: 18),
                label: Text(syncing ? '正在同步' : '同步学业与成绩'),
                onPressed: syncing
                    ? null
                    : () async {
                        if (ref.read(_scopeProvider) != scope ||
                            !ref.read(_matchedProvider)) {
                          return;
                        }
                        await Future.wait([
                          ref.read(degreeProvider.notifier).sync(),
                          ref.read(gradesProvider.notifier).sync(),
                        ]);
                      },
              ),
            ],
          ),
          if (degree?.error != null) Text('学业同步失败：${degree!.error!.message}'),
          if (grades?.error != null) Text('成绩同步失败：${grades!.error!.message}'),
        ],
        if (syncing) const LinearProgressIndicator(),
        if (credit?.hasError ?? false)
          _Retry(
            message: '未能读取本轮通识要求',
            retry: () => ref.invalidate(creditInfoProvider),
          ),
        if (selected.hasError)
          _Retry(
            message: '无法核对已选课程，暂不推荐',
            retry: () => ref.invalidate(selectedCoursesProvider),
          ),
        if (stale)
          _Retry(
            message: '课程未刷新成功，暂停推荐',
            retry: ref.read(coursesOfProvider(scope.account).notifier).load,
          ),
        const Divider(height: 24),
        Text(
          '${kind.label} · ${loading ? '正在核对' : '${suggestions.length} 个候选班'}',
          style: theme.textTheme.titleMedium,
        ),
        if (courses.query.isNotEmpty || courses.filters.isActive)
          const Text('仅匹配当前搜索与筛选结果，清除条件可扩大范围。'),
        if (loading)
          const LinearProgressIndicator()
        else if (kind.isBrowseOnly)
          const Text('全校目录不提供选课检查结果，请切换到所属类别。')
        else if (suggestions.isNotEmpty)
          Text(
            '已排除已知冲突、已选及满额班。优先展示冲突状态明确、有余量且学分接近缺口的教学班。'
            '候选不保证能选或计入该课组，以学校审核为准。点开查看详情。',
            style: note,
          )
        else if (!stale && !selected.hasError)
          const Text(
            '当前没有匹配的候选班。已排除已知冲突、满额、已选和已知已修课程；'
            '已选学分预计可覆盖的通识类别也不再推荐。',
          ),
        if (alternateKinds.isNotEmpty)
          Wrap(
            spacing: 8,
            children: [
              for (final k in alternateKinds)
                TextButton(
                  onPressed: () =>
                      Navigator.pop(context, (kind: k, code: null)),
                  child: Text('查看${k.label}'),
                ),
            ],
          ),
      ],
    );
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      itemCount: suggestions.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return header;
        final suggestion = suggestions[index - 1];
        return _SuggestionTile(
          key: ValueKey(suggestion.teachingClass.teachingClassId),
          suggestion: suggestion,
          volunteer: scope.volunteer,
          classBuilder: classBuilder,
        );
      },
    );
  }
}

class _Retry extends StatelessWidget {
  const _Retry({required this.message, required this.retry});
  final String message;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ),
      TextButton(onPressed: retry, child: const Text('重试')),
    ],
  );
}

class _GapSummary extends StatefulWidget {
  const _GapSummary({
    required this.plan,
    required this.publicGaps,
    required this.publicFirst,
  });
  final DegreePlan? plan;
  final List<PublicCreditGap> publicGaps;
  final bool publicFirst;

  @override
  State<_GapSummary> createState() => _GapSummaryState();
}

class _GapSummaryState extends State<_GapSummary> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final theme = Theme.of(context);
    final auditLines = [
      if (plan != null)
        for (final g in planGaps(plan))
          '课组 · ${g.name}　差 ${creditText(g.missing)} 学分'
              '${(g.selected ?? 0) > 0 ? '（本学期已选 ${creditText(g.selected!)}）' : ''}',
    ];
    final publicLines = [
      for (final gap in widget.publicGaps)
        if ((gap.missing ?? 0) > 0)
          '通识 · ${gap.requirement.category}　差 ${creditText(gap.missing!)} 学分'
              '（已修 ${gap.requirement.earned}，要求 ${gap.requirement.required}）',
      for (final gap in widget.publicGaps)
        if (gap.missing == null) '通识 · ${gap.requirement.category}　要求或已修学分不明',
    ];
    final lines = widget.publicFirst
        ? [...publicLines, ...auditLines]
        : [...auditLines, ...publicLines];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (plan != null) ...[
          Text(plan.name, style: theme.textTheme.titleMedium),
          if (plan.goal > 0)
            Text(
              '已获 ${creditText(plan.earned)} / ${creditText(plan.goal)} 学分　总量还差 ${creditText(plan.missing)}',
            ),
          if (plan.computedAt.isNotEmpty)
            Text('学校核算 ${plan.computedAt}', style: theme.textTheme.bodySmall),
        ],
        if (lines.isEmpty) const Text('未发现明确的分项学分缺口。'),
        for (final line in _expanded ? lines : lines.take(3))
          Padding(padding: const EdgeInsets.only(top: 6), child: Text(line)),
        if (lines.length > 3)
          TextButton(
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(_expanded ? '收起' : '查看其余 ${lines.length - 3} 项'),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            '课组和通识要求可能重叠，不相加。区间按下限计算，已选不等于已获。'
            '推荐时会考虑已知类别的在修学分，不把预选志愿算作已获。',
            style: theme.textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

class _SuggestionTile extends StatelessWidget {
  const _SuggestionTile({
    super.key,
    required this.suggestion,
    required this.volunteer,
    required this.classBuilder,
  });
  final CourseSuggestion suggestion;
  final bool volunteer;
  final CandidateBuilder classBuilder;

  @override
  Widget build(BuildContext context) {
    final s = suggestion;
    final tc = s.teachingClass;
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text('${s.row.courseName}  ${creditText(s.credit)} 学分'),
      subtitle: Text(
        [
          '${s.reason}${s.gap == null ? '' : ' · 差 ${creditText(s.gap!)} 学分'}',
          '${tc.displayTitle}  ${s.seats == null ? '余量未知' : '${volunteer ? '第一志愿' : ''}余 ${s.seats}'}'
              '${s.conflictChecked ? '' : ' · 冲突待核对'}',
          if (tc.teachingPlace.isNotEmpty) tc.teachingPlace,
        ].join('\n'),
      ),
      children: [classBuilder(s.row, tc)],
    );
  }
}
