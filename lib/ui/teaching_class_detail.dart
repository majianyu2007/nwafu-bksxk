/// A bottom sheet showing full teaching-class detail: teacher, time/place,
/// capacity, exam, credit/hours, and any selection limits or conflict.
///
/// Starts from the in-memory tcList row. When an active elective batch is
/// available the sheet performs a live lookup from the school server to
/// enrich fields (teacher info, course introduction, course nature,
/// department name) without downgrading any locally-held data. Falls back
/// silently to the local data on any error.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../data/models.dart';
import '../data/selection_detail_service.dart';
import 'layout.dart';
import 'selection_details.dart';
import 'widgets.dart';

final _detailHtmlTagRe = RegExp(r'<[^>]*>');
final _detailHtmlEntityRe = RegExp(r'&(nbsp|amp|lt|gt|quot|#39);');

String _cleanIntroHtml(String raw) {
  var text = raw.trim();
  if (text.contains('<')) {
    text = text.replaceAll(_detailHtmlTagRe, '');
  }
  if (text.contains('&')) {
    text = text.replaceAllMapped(
      _detailHtmlEntityRe,
      (m) => switch (m[1]) {
        'nbsp' => ' ',
        'amp' => '&',
        'lt' => '<',
        'gt' => '>',
        'quot' => '"',
        '#39' => "'",
        _ => m[0]!,
      },
    );
  }
  return text.trim();
}

Future<void> showTeachingClassDetail(BuildContext context, TeachingClass tc) {
  final dialog = adaptiveSheetIsDialog(context);
  final scope = ProviderScope.containerOf(context, listen: false)
      .read(selectionDetailServiceProvider);
  return showAdaptiveSheet<void>(
    context,
    scrollControlled: true,
    maxWidth: 680,
    builder: (context) => _DetailSheet(tc: tc, scope: scope, inDialog: dialog),
  );
}

class _DetailSheet extends ConsumerStatefulWidget {
  const _DetailSheet({required this.tc, required this.scope, this.inDialog = false});
  final TeachingClass tc;
  final SelectionDetailService? scope;

  /// Presented as a dialog (wide windows): render a plain list instead of a
  /// draggable sheet, which only makes sense anchored to the screen bottom.
  final bool inDialog;

  @override
  ConsumerState<_DetailSheet> createState() => _DetailSheetState();
}

class _DetailSheetState extends ConsumerState<_DetailSheet> {
  late TeachingClass _tc;
  Map<String, dynamic>? _courseDetail;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _tc = widget.tc;
    _tryFetchDetail();
  }

  bool get _matchesBatch =>
      widget.tc.electiveBatchCode.isEmpty ||
      widget.tc.electiveBatchCode == widget.scope?.batchCode;

  void _tryFetchDetail() {
    final batchCode = widget.scope?.batchCode;
    if (batchCode == null || !_matchesBatch) return;

    _loading = true;
    Future(() async {
      if (!mounted || ref.read(selectionDetailServiceProvider) != widget.scope) {
        return;
      }
      try {
        final course = ref.read(courseServiceProvider);
        await Future.wait([
          course
              .fetchTeachingClassDetail(tc: widget.tc, batchCode: batchCode)
              .then((fresh) {
                if (fresh != null && mounted) {
                  setState(() => _tc = fresh);
                }
              }),
          if (widget.tc.courseNumber.isNotEmpty)
            course.fetchCourseDetail(widget.tc.courseNumber).then((detail) {
              if (mounted) {
                setState(() => _courseDetail = detail);
              }
            }),
        ]);
      } catch (_) {
        // Ignore — fall back to local data.
      } finally {
        if (mounted) setState(() => _loading = false);
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Derived data
  // ---------------------------------------------------------------------------

  String get _courseNatureName {
    final d = _courseDetail?['courseNatureName'];
    if (d is String && d.isNotEmpty) return d;
    return _s(_tc.raw['courseNatureName']);
  }

  String get _departmentName {
    final d = _courseDetail?['departmentName'];
    if (d is String && d.isNotEmpty) return d;
    return _s(_tc.raw['departmentName']);
  }

  static String _s(dynamic v) => v == null ? '' : v.toString().trim();

  /// A field from the querykcxx.do payload, or ''.
  String _kcxx(String key) => _s(_courseDetail?[key]);

  /// querykcxx.do gives the exam type as text (上机考试); queryjxb.do only a
  /// code ("2"), which is not worth showing on its own.
  String get _examTypeLabel {
    final text = _kcxx('examtype');
    if (text.isNotEmpty) return text;
    final code = _tc.examType;
    return int.tryParse(code) == null ? code : '';
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    if (ref.watch(selectionDetailServiceProvider) != widget.scope ||
        (widget.scope != null && !_matchesBatch)) {
      return const SelectionScopeChanged();
    }
    if (widget.inDialog) {
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
        children: _content(context),
      );
    }
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      minChildSize: 0.4,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: _content(context),
      ),
    );
  }

  List<Widget> _content(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return [
      SelectableText(_tc.courseName,
          style: Theme.of(context)
              .textTheme
              .headlineSmall
              ?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      Text(
          [
            _tc.displayTitle,
            if (_tc.courseNumber.isNotEmpty) _tc.courseNumber,
          ].join('  '),
          style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 15)),
      const SizedBox(height: 16),

      // Conflict is the thing a user most needs to see before selecting.
      if (_tc.isConflict)
        Container(
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: scheme.errorContainer,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber,
                  color: scheme.onErrorContainer, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('时间冲突',
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: scheme.onErrorContainer)),
                    if (_tc.conflictDesc.isNotEmpty)
                      Text(_tc.conflictDesc,
                          style: TextStyle(
                              color: scheme.onErrorContainer, fontSize: 13)),
                  ],
                ),
              ),
            ],
          ),
        ),

      if (_tc.hasCapacityInfo) ...[
        _CapacityBlock(
          tc: _tc,
          volunteerRound:
              ref.read(sessionProvider).activeBatch?.isVolunteerRound ?? false,
        ),
        const SizedBox(height: 16),
      ],

      _row(Icons.person_outline, '教师', _tc.teacherName),
      _teacherExtra(),
      _lookups(context),

      _row(
          Icons.schedule,
          '时间地点',
          _tc.teachingPlace.isNotEmpty
              ? _tc.teachingPlace
              : _tc.onlinePlatform.isNotEmpty
                  ? '${_tc.onlinePlatform} 网课'
                  : ''),

      if (_tc.credit.isNotEmpty || _tc.hours.isNotEmpty)
        _row(
          Icons.star_outline,
          '学分 / 学时',
          [
            if (_tc.credit.isNotEmpty) '${_tc.credit} 学分',
            if (_tc.hours.isNotEmpty) '${_tc.hours} 学时',
          ].join('  '),
        ),

      if (_tc.courseTypeName.isNotEmpty)
        _row(Icons.category_outlined, '课程类型', _tc.courseTypeName),

      if (_courseNatureName.isNotEmpty &&
          _courseNatureName != _tc.courseTypeName)
        _row(Icons.account_tree_outlined, '课程性质', _courseNatureName),

      if (_departmentName.isNotEmpty)
        _row(Icons.business_outlined, '开课院系', _departmentName),

      if (_tc.teachingMethod.isNotEmpty)
        _row(Icons.cast_for_education, '授课方式', _tc.teachingMethod),
      if (_tc.examTime.isNotEmpty)
        _row(Icons.event_note, '考试时间', _tc.examTime),
      if (_examTypeLabel.isNotEmpty)
        _row(Icons.assignment_outlined, '考核方式', _examTypeLabel),
      if (_kcxx('englishCourseName').isNotEmpty)
        _row(Icons.translate, '英文名', _kcxx('englishCourseName')),
      if (_kcxx('courselanguage').isNotEmpty)
        _row(Icons.language, '授课语言', _kcxx('courselanguage')),
      if (_kcxx('courselevel').isNotEmpty)
        _row(Icons.stairs_outlined, '课程层次', _kcxx('courselevel')),
      if (_tc.recommendSchoolClass.isNotEmpty)
        _row(Icons.groups_outlined, '推荐班级', _tc.recommendSchoolClass),

      _introBlock(),

      if (_tc.hasTest)
        _row(Icons.science_outlined, '实验课', '选课时需选择实验教学班'),
      if (_tc.hasBook) _row(Icons.menu_book_outlined, '教材', '有教材可征订'),
      if (_tc.limits.isNotEmpty)
        _row(Icons.lock_outline, '选课限制', _tc.limits.join('；')),
      _row(Icons.tag, '教学班号', _tc.teachingClassId),
    ];
  }

  Widget _lookups(BuildContext context) {
    if (widget.scope == null) {
      return const Text('登录选课系统并选择轮次后，可查看方案和成绩。');
    }
    final number = _tc.courseNumber;
    var teachers = CourseTeacher.fromClass(_tc);
    // A fresh queryjxb row can replace a catalogue tuple with a plain name.
    if (teachers.isEmpty && !identical(_tc, widget.tc)) {
      teachers = CourseTeacher.fromClass(widget.tc);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          if (!_loading && teachers.isEmpty && _tc.teacherName.isNotEmpty)
            const Tooltip(
              message: '选课系统未提供可查询的教师编号',
              child: TextButton(
                onPressed: null,
                child: Text('暂无教师详情'),
              ),
            ),
          for (final teacher in teachers)
            TextButton.icon(
              icon: const Icon(Icons.person_search_outlined),
              label: Text(teachers.length == 1 ? '教师详情' : teacher.label),
              onPressed: () => showCourseTeacher(context, teacher),
            ),
          if (number.isNotEmpty)
            TextButton.icon(
              icon: const Icon(Icons.account_tree_outlined),
              label: const Text('课程所属方案'),
              onPressed: () => showCoursePlans(context, number),
            ),
          TextButton.icon(
            icon: const Icon(Icons.grading_outlined),
            label: const Text('成绩详情'),
            onPressed: () => showSelectionScores(context, courseNumber: number),
          ),
        ],
      ),
    );
  }

  /// Optional second row under the teacher name with title / department from the
  /// live course detail. Shows a tiny spinner while the detail is loading.
  Widget _teacherExtra() {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.only(left: 30, bottom: 8),
        child: SizedBox(
          width: 12,
          height: 12,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      );
    }
    final withTitle = _tc.teacherWithTitle;
    if (withTitle.isEmpty || withTitle == _tc.teacherName) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(left: 30, bottom: 8),
      child: Text(
        withTitle,
        style: TextStyle(
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }

  /// Course introduction block sourced from the live course-detail map.
  /// Strips HTML tags if present. Shows a tiny spinner while loading.
  Widget _introBlock() {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            const SizedBox(width: 8),
            Text('加载课程简介…',
                style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.onSurfaceVariant)),
          ],
        ),
      );
    }
    final rawIntro = _courseDetail?['introduction'] ??
        _courseDetail?['coursesummary'] ??
        _courseDetail?['courseoutline'] ??
        _courseDetail?['content'] ??
        _courseDetail?['description'];
    if (rawIntro == null) return const SizedBox.shrink();
    final text = _cleanIntroHtml(rawIntro.toString());
    if (text.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          '课程简介',
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 6),
        SelectableText(text, style: const TextStyle(fontSize: 14)),
      ],
    );
  }

  Widget _row(IconData icon, String label, String value) =>
      DetailRow(label, value, icon: icon);
}

class _CapacityBlock extends StatelessWidget {
  const _CapacityBlock({required this.tc, this.volunteerRound = false});
  final TeachingClass tc;
  final bool volunteerRound;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: CapacityBar(
        selected: volunteerRound ? tc.firstVolunteers : tc.numberOfSelected,
        capacity: tc.classCapacity,
        label: volunteerRound ? '第一志愿' : null,
      ),
    );
  }
}
