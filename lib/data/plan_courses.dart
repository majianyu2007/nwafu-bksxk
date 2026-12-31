import 'dart:convert';

String _field(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text == 'null' ? '' : text;
}

/// A row of 个人方案查询 → 指导计划. XDXQ is a comma-separated list of
/// one-based plan semesters, not calendar years or the student's transcript.
class PlanCourse {
  const PlanCourse._(
    this.code,
    this.name,
    this.groupId,
    this.groupName,
    this.nature,
    this.credit,
    this.semesters,
  );

  final String code;
  final String name;
  final String groupId;
  final String groupName;
  final String nature;
  final double? credit;
  final List<int> semesters;

  factory PlanCourse.fromRow(Map<String, dynamic> row) {
    final name = _field(row['KCM']);
    if (name.isEmpty) throw const FormatException('Missing plan course name');
    final terms = <int>{};
    for (final part in _field(row['XDXQ']).split(',')) {
      final value = part.trim();
      if (value.isEmpty || value == '0') continue;
      final term = int.tryParse(value);
      if (term == null || term < 1) {
        throw const FormatException('Invalid plan semester');
      }
      terms.add(term);
    }
    final credit = double.tryParse(_field(row['XF']));
    return PlanCourse._(
      _field(row['KCH']),
      name,
      _field(row['KZH']),
      _field(row['KZM']),
      _field(row['KCXZDM_DISPLAY']),
      credit != null && credit.isFinite && credit >= 0 ? credit : null,
      terms.toList()..sort(),
    );
  }

  Map<String, Object?> _toRow() => {
    'KCH': code,
    'KCM': name,
    'KZH': groupId,
    'KZM': groupName,
    'KCXZDM_DISPLAY': nature,
    'XF': credit,
    'XDXQ': semesters.join(','),
  };
}

class PlanCourses {
  PlanCourses(this.courses, this.syncedAt);
  final List<PlanCourse> courses;
  final DateTime syncedAt;

  String encode() => jsonEncode({
    'syncedAt': syncedAt.toIso8601String(),
    'courses': [for (final course in courses) course._toRow()],
  });

  static PlanCourses? decode(String? raw) {
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw);
      if (json case {
        'syncedAt': final String stamp,
        'courses': final List list,
      }) {
        final courses = <PlanCourse>[];
        for (final row in list) {
          if (row is! Map<String, dynamic>) return null;
          courses.add(PlanCourse.fromRow(row));
        }
        return PlanCourses(courses, DateTime.parse(stamp));
      }
    } on FormatException {
      return null;
    }
    return null;
  }
}
