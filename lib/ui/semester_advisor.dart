import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/degree_providers.dart';
import '../app/edu_providers.dart';
import '../app/providers.dart';
import '../core/constants.dart';
import '../core/web_env.dart';
import '../data/academic_calendar.dart';
import '../data/course_advisor.dart';
import '../data/degree_audit.dart';
import '../data/models.dart';
import 'courses_controller.dart';
import 'selected_page.dart' show selectedCoursesProvider;
import 'widgets.dart';

/// The timetable cache can be a manually browsed past or future term.
final advisingTermProvider = FutureProvider.autoDispose<String>((ref) async {
  ref.watch(eduSessionProvider.select((s) => s.account?.username));
  return (await ref.watch(eduClientProvider).ehall.currentTerm()).code;
});

/// One read per enabled category, never one search per curriculum course.
/// Do not overwrite the user's current search or trust a stale cached list.
final _offers = FutureProvider.autoDispose.family<List<CourseRow>, CourseKind>((
  ref,
  kind,
) {
  final id = ref.watch(activeAccountIdProvider);
  final student = ref.watch(sessionProvider.select((s) => s.student));
  final batch = ref.watch(sessionProvider.select((s) => s.activeBatch));
  if (id == null || student == null || batch == null) {
    return const <CourseRow>[];
  }
  ref.watch(currentSelectionRevisionProvider);
  final rows = ref.watch(
    coursesOfProvider(id).select(
      (live) =>
          live.kind == kind &&
              live.query.isEmpty &&
              live.filters.official.isEmpty &&
              live.loadedOnce &&
              !live.loading &&
              live.cachedAt == null &&
              live.error == null
          ? live.rows
          : null,
    ),
  );
  if (rows != null) return rows;
  return ref
      .watch(courseServiceProvider)
      .fetchCourses(
        kind: kind,
        studentCode: student.studentCode,
        campus: student.campus,
        batchCode: batch.code,
      );
});

class SemesterAdvisor extends ConsumerStatefulWidget {
  const SemesterAdvisor({
    super.key,
    required this.plan,
    required this.kind,
    required this.onOpen,
  });
  final DegreePlan plan;
  final CourseKind kind;
  final void Function(CourseKind, String) onOpen;

  @override
  ConsumerState<SemesterAdvisor> createState() => _SemesterAdvisorState();
}

class _SemesterAdvisorState extends ConsumerState<SemesterAdvisor> {
  int? _chosen;

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final batch = session.activeBatch;
    final student = session.student;
    if (batch == null ||
        student == null ||
        !sameStudent(
          student.studentCode,
          ref.watch(eduSessionProvider).account?.username,
        )) {
      return const SizedBox.shrink();
    }
    final plan = widget.plan;
    final cohort = plan.cohort.isEmpty ? student.grade : plan.cohort;
    final source = planCoursesProvider(plan.id);
    final snapshot = ref.watch(source);
    final state = snapshot.asData?.value;
    final data = state?.data;
    final term = ref.watch(advisingTermProvider);
    final grades = ref.watch(gradesProvider);
    final round = planSemester(cohort, AcademicTerm.fromBatch(batch).id);
    final next = planSemester(cohort, term.asData?.value ?? '', next: true);
    final target = _chosen ?? next ?? round;
    final terms = <int>{
      if (next != null) next,
      if (round != null) round,
      if (target != null) target,
      if (data != null)
        for (final course in data.courses) ...course.semesters,
    }.toList()..sort();
    final live = !term.isLoading && target != null && target == round;
    final selected = live ? ref.watch(selectedCoursesProvider) : null;
    final kinds = widget.kind == CourseKind.fxkc
        ? const [CourseKind.fxkc]
        : const [
            CourseKind.fankc,
            CourseKind.tjkc,
            CourseKind.tykc,
            CourseKind.xgxk,
          ];
    final offers = <CourseKind, List<CourseRow>>{};
    final failed = <CourseKind>[];
    var loading =
        term.isLoading ||
        snapshot.isLoading ||
        state?.loading == true ||
        grades.loading ||
        selected?.isLoading == true;
    if (live &&
        data != null &&
        grades.book != null &&
        selected?.hasError != true) {
      for (final kind in kinds.where(batch.showsKind)) {
        final list = ref.watch(_offers(kind));
        if (list.isLoading) {
          loading = true;
        } else if (list.hasError) {
          failed.add(kind);
        } else {
          offers[kind] = list.requireValue;
        }
      }
    }
    final ready = !loading && grades.book != null && selected?.hasError != true;
    final picks = ready && target != null && data != null
        ? semesterPicks(
            plan: plan,
            courses: data.courses,
            semester: target,
            grades: grades.book!.records,
            selected: selected?.asData?.value ?? const [],
            offers: offers,
            batch: batch,
          )
        : const <SemesterPick>[];
    final count = picks.where((p) => p.matches.isNotEmpty).length;
    final required = picks.where((p) => p.nature == '必修').length;
    final note = Theme.of(context).textTheme.bodySmall;
    Widget retry(
      String message,
      VoidCallback onPressed, [
      String label = '重试',
    ]) => Row(
      children: [
        Expanded(child: Text(message)),
        TextButton(onPressed: onPressed, child: Text(label)),
      ],
    );
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(plan.name, style: Theme.of(context).textTheme.titleMedium),
        if (terms.isNotEmpty)
          DropdownButton<int>(
            value: target,
            isExpanded: true,
            hint: const Text('选择建议修读学期'),
            items: [
              for (final t in terms)
                DropdownMenuItem(
                  value: t,
                  child: Text(
                    '第 $t 学期${t == next ? ' · 下学期' : ''}${t == round ? ' · 当前轮次' : ''}',
                  ),
                ),
            ],
            onChanged: (t) => setState(() => _chosen = t),
          ),
        if (term.hasError)
          retry(
            '未取得教务当前学期，请核对所选学期。',
            () => ref.invalidate(advisingTermProvider),
          ),
        if (loading) const LinearProgressIndicator(),
        if (state?.error != null || snapshot.hasError)
          retry(
            data == null
                ? state?.error?.message ?? '无法读取学期课程'
                : '方案刷新失败，显示上次同步的课程。',
            isPlanCourseBridgeReady
                ? () => ref.invalidate(source)
                : openWebBridgeInstaller,
            isPlanCourseBridgeReady ? '重试' : '更新桥接脚本',
          ),
        if (grades.book == null && !grades.loading)
          retry(
            '请先同步成绩，排除已通过的课程。',
            ref.read(gradesProvider.notifier).sync,
            '同步成绩',
          ),
        if (selected?.hasError == true)
          retry(
            '无法核对本轮已选课程，暂停推荐。',
            () => ref.invalidate(selectedCoursesProvider),
          ),
        if (failed.isNotEmpty)
          retry('${failed.map((k) => k.label).join('、')}读取失败，匹配结果不完整。', () {
            for (final k in failed) {
              ref.invalidate(_offers(k));
            }
          }),
        if (ready && data != null && target != null) ...[
          if (!live)
            Text(
              round == null
                  ? '无法确认轮次对应的学期，仅列出方案课程。'
                  : '当前轮次是第 $round 学期。切换到第 $target 学期的轮次后，再匹配教学班和已选课程。',
            ),
          if (picks.isEmpty)
            Text(
              data.courses.any((c) => c.semesters.contains(target))
                  ? '已排除已通过、已选和已达标的选修课组，没有待选课程。'
                  : '方案未列出第 $target 学期的课程。',
            )
          else ...[
            Text(
              '必修 $required 门${live ? ' · ${picks.length} 门中有 $count 门匹配到候选班' : ''}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            Text('必修优先，选修课按课组缺口挑选。多学期课程只列一次。', style: note),
          ],
        ],
      ],
    );
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
      itemCount: picks.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return header;
        final pick = picks[index - 1];
        final c = pick.course;
        final best = pick.matches.firstOrNull;
        final group = pick.group;
        final status = best == null
            ? null
            : [
                '${pick.matches.length} 个候选班',
                best.tc.displayTitle,
                if (best.seats == null)
                  '余量未知'
                else
                  '${batch.isVolunteerRound ? '第一志愿' : ''}余 ${best.seats}',
                if (!best.checked) '冲突待核对',
              ].join(' · ');
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(c.name),
          subtitle: Text(
            [
              [
                if (c.code.isNotEmpty) c.code,
                if (c.nature.isNotEmpty)
                  c.nature
                else if (pick.nature.isNotEmpty)
                  '${pick.nature}（课组）'
                else
                  '性质未标注',
                if (c.credit != null) '${formatCredit(c.credit!)} 学分',
                if (c.semesters.length > 1) '第 ${c.semesters.join('、')} 学期可修',
              ].join(' · '),
              if (group != null && group.short)
                '${group.name}还差 ${formatCredit(group.missing)} 学分',
              if (status != null)
                status
              else if (live)
                c.code.isEmpty
                    ? '缺少课程号，无法匹配'
                    : pick.blocked.isNotEmpty
                    ? pick.blocked.join('、')
                    : '本轮未匹配到教学班',
            ].join('\n'),
          ),
          trailing: best == null ? null : const Icon(Icons.chevron_right),
          onTap: best == null ? null : () => widget.onOpen(best.kind, c.code),
        );
      },
    );
  }
}
