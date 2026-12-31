import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/degree_providers.dart';
import '../app/edu_providers.dart';
import '../core/web_env.dart';
import '../data/degree_audit.dart';
import '../data/plan_courses.dart';
import 'widgets.dart';

class SemesterCourses extends ConsumerStatefulWidget {
  const SemesterCourses({super.key, required this.plan});
  final DegreePlan plan;

  @override
  ConsumerState<SemesterCourses> createState() => _SemesterCoursesState();
}

class _SemesterCoursesState extends ConsumerState<SemesterCourses>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final provider = planCoursesProvider(widget.plan.id);
    final result = ref.watch(provider);
    final state = result.asData?.value;
    final data = state?.data;
    final failure = state?.error;
    final loading = result.isLoading || state?.loading == true;
    void refresh() => ref.invalidate(provider);
    if (loading && data == null) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: '同步学期课程'),
      );
    }
    final retry = TextButton(
      onPressed: isPlanCourseBridgeReady ? refresh : openWebBridgeInstaller,
      child: Text(isPlanCourseBridgeReady ? '重试' : '更新桥接脚本'),
    );
    if (data == null) {
      return ListView(
        padding: const EdgeInsets.all(20),
        children: [
          EmptyState(
            icon: Icons.cloud_off_outlined,
            title: failure?.message ?? '无法加载学期课程',
            subtitle: failure?.hint,
          ),
          retry,
        ],
      );
    }
    final grades = ref.watch(gradesProvider.select((s) => s.book));
    final passed = <String>{
      if (grades != null)
        for (final r in grades.records)
          if (r.passed &&
              r.scoreText.isNotEmpty &&
              r.courseCode.trim().isNotEmpty)
            r.courseCode.trim(),
    };
    return _SemesterList(
      plan: widget.plan,
      data: data,
      passed: passed,
      onRefresh: loading ? null : refresh,
      notice: failure == null
          ? null
          : NoticeStrip(
              text: '${failure.message}。以下为上次同步的课程。',
              icon: Icons.cloud_off_outlined,
              error: true,
              action: retry,
            ),
    );
  }
}

String _label(int term) => switch (term) {
  -1 => '全部学期',
  0 => '未指定学期',
  _ => '第 $term 学期',
};

class _SemesterList extends StatefulWidget {
  const _SemesterList({
    required this.plan,
    required this.data,
    required this.passed,
    required this.onRefresh,
    required this.notice,
  });
  final DegreePlan plan;
  final PlanCourses data;
  final Set<String> passed;
  final VoidCallback? onRefresh;
  final Widget? notice;

  @override
  State<_SemesterList> createState() => _SemesterListState();
}

class _SemesterListState extends State<_SemesterList> {
  int _term = -1;
  bool _requiredOnly = false;
  bool _hidePassed = false;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final courses = widget.data.courses;
    final terms = courses.expand((c) => c.semesters).toSet().toList()..sort();
    if (courses.any((c) => c.semesters.isEmpty)) terms.add(0);
    final selected = terms.contains(_term) ? _term : -1;
    final groups = {for (final g in widget.plan.allGroups) g.id: g};
    final rows = <int, List<PlanCourse>>{};
    String group(PlanCourse c) =>
        c.groupName.isEmpty ? groups[c.groupId]?.name ?? '' : c.groupName;
    String nature(PlanCourse c) =>
        c.nature.isEmpty ? groups[c.groupId]?.nature ?? '' : c.nature;
    String natureLabel(PlanCourse c) {
      if (c.nature.isNotEmpty) return c.nature;
      final inferred = nature(c);
      return inferred.isEmpty ? '性质未标注' : '$inferred（课组）';
    }

    for (final c in courses) {
      if (_requiredOnly && nature(c) != '必修') continue;
      if (_hidePassed && widget.passed.contains(c.code)) continue;
      if (_query.isNotEmpty &&
          !c.code.toLowerCase().contains(_query) &&
          !c.name.toLowerCase().contains(_query) &&
          !group(c).toLowerCase().contains(_query)) {
        continue;
      }
      for (final t in c.semesters.isEmpty ? const [0] : c.semesters) {
        if (selected == -1 || selected == t) (rows[t] ??= []).add(c);
      }
    }
    final date = widget.data.syncedAt.toLocal();
    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ?widget.notice,
                if (widget.onRefresh == null) const LinearProgressIndicator(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.plan.name,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    IconButton(
                      tooltip: '刷新学期课程',
                      icon: const Icon(Icons.refresh),
                      onPressed: widget.onRefresh,
                    ),
                  ],
                ),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '课程名、课程号或课组',
                  ),
                  onChanged: (text) =>
                      setState(() => _query = text.trim().toLowerCase()),
                ),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DropdownButton<int>(
                      value: selected,
                      items: [
                        for (final term in [-1, ...terms])
                          DropdownMenuItem(
                            value: term,
                            child: Text(_label(term)),
                          ),
                      ],
                      onChanged: (t) => setState(() => _term = t ?? -1),
                    ),
                    FilterChip(
                      label: const Text('仅必修'),
                      selected: _requiredOnly,
                      onSelected: (v) => setState(() => _requiredOnly = v),
                    ),
                    if (widget.passed.isNotEmpty)
                      FilterChip(
                        label: const Text('隐藏已通过'),
                        selected: _hidePassed,
                        onSelected: (v) => setState(() => _hidePassed = v),
                      ),
                  ],
                ),
                Text(
                  '${date.year}-${date.month}-${date.day} 同步 · 同一门课可列在多个建议学期，选修课按课组要求选读。',
                  style: theme.textTheme.bodySmall,
                ),
                if (rows.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 32),
                    child: Text(
                      courses.isEmpty ? '学校尚未列出方案课程' : '没有匹配的课程',
                      textAlign: TextAlign.center,
                    ),
                  ),
              ],
            ),
          ),
        ),
        for (final t in terms)
          if (rows[t] case final list?) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
                child: Text(
                  '${_label(t)} · ${list.length} 门',
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ),
            SliverList.builder(
              itemCount: list.length,
              itemBuilder: (context, i) {
                final c = list[i];
                return ListTile(
                  title: Text(c.name),
                  subtitle: Text(
                    [
                      if (c.code.isNotEmpty) c.code,
                      natureLabel(c),
                      if (c.credit case final credit?)
                        '${formatCredit(credit)} 学分',
                      if (group(c).isNotEmpty) group(c),
                      if (c.semesters.length > 1)
                        '第 ${c.semesters.join('、')} 学期',
                    ].join(' · '),
                  ),
                  trailing: widget.passed.contains(c.code)
                      ? const Tooltip(
                          message: '成绩单中该课程号已通过',
                          child: Icon(
                            Icons.check_circle_outline,
                            semanticLabel: '已通过',
                          ),
                        )
                      : null,
                );
              },
            ),
          ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}
