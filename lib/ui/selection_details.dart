/// On-demand, read-only views of the selection system (not the ehall grades).
library;

import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../core/errors.dart';
import '../data/selection_detail_service.dart';
import 'layout.dart';
import 'widgets.dart';

/// Replaced on a change of account, session client, student or active batch.
/// No results are stored in this provider: closing a sheet discards its data.
final selectionDetailServiceProvider = Provider<SelectionDetailService?>((ref) {
  final (phase, student, batch) = ref.watch(
    sessionProvider.select(
      (s) => (s.phase, s.student?.studentCode ?? '', s.activeBatch?.code ?? ''),
    ),
  );
  if (phase != AuthPhase.loggedIn || student.isEmpty || batch.isEmpty) {
    return null;
  }
  return SelectionDetailService(
    ref.watch(currentScopeProvider).client,
    studentCode: student,
    batchCode: batch,
  );
});

class SelectionScopeChanged extends StatelessWidget {
  @Preview(name: '选课详情 · 账号或轮次已切换')
  const SelectionScopeChanged({super.key});

  @override
  Widget build(BuildContext context) => const SingleChildScrollView(
    child: EmptyState(
      icon: Icons.switch_account_outlined,
      title: '账号或轮次已切换',
      subtitle: '请返回列表，重新打开详情。',
    ),
  );
}

Future<void> showSelectionScores(
  BuildContext context, {
  String courseNumber = '',
}) => _showLookup<Map<String, List<SelectionScore>>>(
  context,
  title: '成绩详情',
  load: (service, _) => service.scores(),
  content: (terms, _, _) => _Scores(terms, courseNumber),
);

Future<void> showCourseTeacher(BuildContext context, CourseTeacher teacher) =>
    _showLookup<Map<String, String>>(
      context,
      title: '教师详情 · ${teacher.label}',
      load: (service, _) => service.teacher(teacher),
      content: (fields, _, _) => ListView(
        shrinkWrap: true,
        children: [
          if (fields.isEmpty) const Text('暂无公开的教师资料'),
          for (final entry in fields.entries) DetailRow(entry.key, entry.value),
        ],
      ),
    );

Future<void> showCoursePlans(
  BuildContext context,
  String courseNumber,
) => _showLookup<({List<CoursePlan> rows, int totalCount})>(
  context,
  title: '课程所属方案 · $courseNumber',
  load: (service, page) => service.plans(courseNumber, page),
  content: (data, page, go) {
    const size = SelectionDetailService.planPageSize;
    final pages = (data.totalCount / size).ceil();
    return ListView(
      key: ValueKey(page),
      shrinkWrap: true,
      children: [
        if (page > 0 || pages > 1)
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              IconButton(
                tooltip: '上一页',
                onPressed: page > 0 ? () => go(page - 1) : null,
                icon: const Icon(Icons.chevron_left),
              ),
              Text(
                page < pages
                    ? '第 ${page + 1} / $pages 页 · 共 ${data.totalCount} 条'
                    : '本页已无记录',
              ),
              IconButton(
                tooltip: '下一页',
                onPressed: page + 1 < pages ? () => go(page + 1) : null,
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        if (data.rows.isEmpty) const Text('暂无课程所属方案'),
        for (final plan in data.rows)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              [
                if (plan.cohort.isNotEmpty)
                  plan.cohort.endsWith('级') ? plan.cohort : '${plan.cohort}级',
                if (plan.type.isNotEmpty) plan.type,
                if (plan.nature.isNotEmpty) plan.nature,
              ].join(' · '),
            ),
            subtitle: plan.department.isEmpty ? null : Text(plan.department),
          ),
      ],
    );
  },
);

/// Tie the request and the rendered data to the scope at the moment of the
/// tap. An account change must not reissue the old query under a new identity.
Future<void> _showLookup<T>(
  BuildContext context, {
  required String title,
  required Future<T> Function(SelectionDetailService service, int page) load,
  required Widget Function(T value, int page, ValueChanged<int> go) content,
}) {
  final scope = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(selectionDetailServiceProvider);
  var page = 0;
  Future<T>? request;
  return showAdaptiveSheet<void>(
    context,
    scrollControlled: true,
    builder: (context) => SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .8,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: Consumer(
                  builder: (context, ref, _) {
                    if (scope == null) return const Text('请先登录选课系统并选择轮次');
                    if (ref.watch(selectionDetailServiceProvider) != scope) {
                      return const SelectionScopeChanged();
                    }
                    return StatefulBuilder(
                      builder: (context, setState) {
                        void go(int next) => setState(() {
                          page = next;
                          request = load(scope, page);
                        });
                        return FutureBuilder<T>(
                          future: request ??= load(scope, page),
                          builder: (context, snapshot) {
                            if (snapshot.connectionState !=
                                ConnectionState.done) {
                              return LinearProgressIndicator(
                                semanticsLabel: '正在加载$title',
                              );
                            }
                            final error = snapshot.error;
                            if (error != null) {
                              return ListView(
                                shrinkWrap: true,
                                children: [
                                  Text(
                                    error is AppError
                                        ? error.message
                                        : '暂时无法读取，请稍后重试',
                                  ),
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      if (page > 0)
                                        TextButton(
                                          onPressed: () => go(page - 1),
                                          child: const Text('上一页'),
                                        ),
                                      if (error is! AppError ||
                                          error.kind !=
                                              AppErrorKind.batchClosed)
                                        TextButton(
                                          onPressed: () => go(page),
                                          child: const Text('重试'),
                                        ),
                                    ],
                                  ),
                                ],
                              );
                            }
                            return content(snapshot.requireData, page, go);
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Scores extends StatefulWidget {
  const _Scores(this.terms, this.courseNumber);
  final Map<String, List<SelectionScore>> terms;
  final String courseNumber;

  @override
  State<_Scores> createState() => _ScoresState();
}

class _ScoresState extends State<_Scores> {
  late bool _onlyCourse = widget.courseNumber.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final terms = widget.terms;
    if (terms.isEmpty) return const Text('选课系统暂无成绩记录');
    final byTerm = <String, List<SelectionScore>>{};
    if (_onlyCourse) {
      for (final term in terms.entries) {
        for (final row in term.value) {
          if (row.courseNumber == widget.courseNumber) {
            (byTerm[term.key] ??= []).add(row);
          }
        }
      }
    }
    final visible = _onlyCourse ? byTerm : terms;
    return ListView(
      shrinkWrap: true,
      children: [
        if (widget.courseNumber.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilterChip(
              label: Text('仅本课 · ${widget.courseNumber}'),
              selected: _onlyCourse,
              onSelected: (value) => setState(() => _onlyCourse = value),
            ),
          ),
        if (visible.isEmpty) const Text('暂无本课成绩，取消筛选可按学期查看所有课程。'),
        for (final term in visible.entries)
          ExpansionTile(
            key: ValueKey((term.key, _onlyCourse)),
            tilePadding: EdgeInsets.zero,
            title: Text('${term.key} · ${term.value.length} 条'),
            initiallyExpanded: _onlyCourse || term.key == terms.keys.first,
            children: [
              for (final row in term.value)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    row.courseName.isEmpty ? row.courseNumber : row.courseName,
                  ),
                  subtitle: Text(
                    [
                      if (row.courseName.isNotEmpty &&
                          row.courseNumber.isNotEmpty)
                        row.courseNumber,
                      if (row.credit.isNotEmpty) '${row.credit} 学分',
                      if (row.retakeType.isNotEmpty) row.retakeType,
                      '成绩：${row.score.isEmpty ? '未公布' : row.score}',
                    ].join(' · '),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
