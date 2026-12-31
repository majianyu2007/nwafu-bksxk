import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/degree_providers.dart';
import '../data/degree_audit.dart';
import 'layout.dart';
import 'semester_courses.dart';
import 'widgets.dart';

/// The school sets credit targets at multiple levels. Keep the parent path
/// visible and never add parent and child requirements together.
class PersonalPlanPage extends ConsumerWidget {
  const PersonalPlanPage({super.key, required this.planId});
  final String planId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final audit = ref.watch(degreeProvider.select((state) => state.audit));
    final plan = audit?.plans.where((p) => p.id == planId).firstOrNull;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('个人培养方案'),
          bottom: plan == null
              ? null
              : const TabBar(
                  tabs: [
                    Tab(text: '课组要求'),
                    Tab(text: '学期课程'),
                  ],
                ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: kReadableMaxWidth),
              child: plan == null
                  ? const Text('当前账号无此方案，请返回学业进度重新选择。')
                  : TabBarView(
                      children: [
                        _Requirements(plan: plan, key: ObjectKey(plan)),
                        SemesterCourses(plan: plan),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Requirements extends StatefulWidget {
  const _Requirements({super.key, required this.plan});
  final DegreePlan plan;
  @override
  State<_Requirements> createState() => _RequirementsState();
}

class _RequirementsState extends State<_Requirements> {
  String _query = '';
  String? _nature;
  bool _open = false;
  bool _short = false;

  Iterable<(DegreeGroup, String)> _walk(
    List<DegreeGroup> groups,
    String parent,
  ) sync* {
    for (final group in groups) {
      final path = parent.isEmpty ? group.name : '$parent / ${group.name}';
      if ((_nature == null || group.nature == _nature) &&
          (!_open || (group.openCourses ?? 0) > 0) &&
          (!_short || group.short) &&
          path.toLowerCase().contains(_query)) {
        yield (group, parent);
      }
      yield* _walk(group.children, path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final theme = Theme.of(context);
    final rows = _walk(plan.groups, '').toList();
    final natures = {
      for (final g in plan.allGroups)
        if (g.nature.isNotEmpty) g.nature,
    };
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Text(plan.name, style: theme.textTheme.titleMedium),
        Text(
          '毕业要求 ${formatCredit(plan.goal)} 学分 · 已修 ${formatCredit(plan.earned)} 学分',
        ),
        const SizedBox(height: 12),
        TextField(
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: '搜索课组',
          ),
          onChanged: (s) => setState(() => _query = s.trim().toLowerCase()),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          children: [
            for (final nature in natures)
              ChoiceChip(
                label: Text(nature),
                selected: _nature == nature,
                onSelected: (v) => setState(() => _nature = v ? nature : null),
              ),
            FilterChip(
              label: const Text('学分未满'),
              selected: _short,
              onSelected: (v) => setState(() => _short = v),
            ),
            FilterChip(
              label: const Text('本学期有课'),
              selected: _open,
              onSelected: (v) => setState(() => _open = v),
            ),
          ],
        ),
        const Divider(),
        if (rows.isEmpty) Text(plan.groups.isEmpty ? '教务系统未返回课组要求' : '没有匹配的课组'),
        for (final (g, parent) in rows)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(g.name),
            subtitle: Text(
              [
                if (parent.isNotEmpty) parent,
                [
                  if (g.nature.isNotEmpty) g.nature,
                  '已修 ${formatCredit(g.earned)} / 要求 ${formatCredit(g.goal)} 学分',
                  if (g.selected case final selected?)
                    '已选 ${formatCredit(selected)} 学分',
                  if (g.openCourses case final count?) '本学期可选 $count 门',
                ].join(' · '),
              ].join('\n'),
            ),
            trailing: g.short
                ? Text(
                    '差 ${formatCredit(g.missing)} 学分',
                    style: TextStyle(color: theme.colorScheme.primary),
                  )
                : g.passed
                ? const Icon(Icons.check_circle_outline, semanticLabel: '已达标')
                : null,
          ),
      ],
    );
  }
}
