import 'dart:convert';

import '../core/constants.dart';
import '../core/errors.dart';
import 'api_client.dart';
import 'models.dart';

/// Only live queries use these codes. Whole-school filters must work with
/// the downloaded catalogue even when the dictionaries are unreachable.
enum CourseFacet {
  grade('年级', 'NJ'),
  college('院系', 'YX'),
  major('专业', 'ZY'),
  nature('课程性质', 'KCXZ'),
  type('课程类别', 'KCLB'),
  publicCategory('通识类别', 'XGXKLBDM'),
  section('课程板块', 'KCBK'),
  retake('重修选课类型', 'CXCKLX');

  const CourseFacet(this.label, this.token);
  final String label;
  final String token;
}

String? _programPrefix(CourseKind kind) => switch (kind) {
  CourseKind.fawkc => 'ZX',
  CourseKind.fxkc => 'FX',
  _ => null,
};

/// grablessons.js prepends each program token (including the trailing comma
/// for an empty keyword), but appends the two public-course tokens.
String courseQueryContent(
  CourseKind kind,
  String keyword,
  Map<CourseFacet, DictEntry> selected,
) {
  if (kind.isBrowseOnly || selected.isEmpty) return keyword;
  if (kind == CourseKind.xgxk) {
    return [
      if (keyword.isNotEmpty) keyword,
      for (final field in const [
        CourseFacet.publicCategory,
        CourseFacet.section,
      ])
        if (selected[field] case final entry?) '${field.token}:${entry.code}',
    ].join(',');
  }
  final prefix = _programPrefix(kind);
  return [
    if (prefix != null) ...[
      if (selected[CourseFacet.major] case final major?)
        if (selected.containsKey(CourseFacet.grade) &&
            selected.containsKey(CourseFacet.college))
          '${prefix}ZY:${major.code}',
      if (selected[CourseFacet.college] case final college?)
        '${prefix}YX:${college.code}',
      if (selected[CourseFacet.grade] case final grade?)
        '${prefix}NJ:${grade.code}',
    ],
    if (kind == CourseKind.cxkc && selected.containsKey(CourseFacet.retake))
      'CXCKLX:${selected[CourseFacet.retake]!.code}',
    if (selected[CourseFacet.type] case final type?) 'KCLB:${type.code}',
    if (selected[CourseFacet.nature] case final nature?) 'KCXZ:${nature.code}',
    keyword,
  ].join(',');
}

/// The three authenticated dictionaries are JSON objects encoded in `msg`.
/// A single zy.do response covers every (grade, college) pair, so changing
/// either selection never requires another request or reuses a stale major.
class ProgramOptions {
  ProgramOptions._(this.entries, this._majors);
  final List<DictEntry> entries;
  final Map<(String, String), List<DictEntry>> _majors;

  List<DictEntry> majorsFor(String grade, String college) =>
      _majors[(grade, college)] ?? const [];

  static Future<ProgramOptions> fetch(
    ApiClient client,
    CourseKind kind,
    CourseFacet field,
  ) async {
    final prefix = _programPrefix(kind);
    if (prefix == null ||
        !const {
          CourseFacet.grade,
          CourseFacet.college,
          CourseFacet.major,
        }.contains(field)) {
      throw ArgumentError('该课程类别不支持${field.label}筛选');
    }
    final path = '${prefix.toLowerCase()}/${field.token.toLowerCase()}';
    final response = await client.getJson('/sys/xsxkapp/publicinfo/$path.do');
    if (!response.ok) {
      throw AppError.fromBusiness(
        response.code,
        response.msg.isEmpty ? '${field.label}列表暂时不可用' : response.msg,
      );
    }
    final entries = <DictEntry>[];
    final majors = <(String, String), List<DictEntry>>{};
    try {
      final data = jsonDecode(response.msg);
      if (data is! Map<String, dynamic>) throw const FormatException();
      for (final item in data.entries) {
        final code = item.key.trim();
        final value = item.value;
        if (code.isEmpty || value == null) continue;
        if (field == CourseFacet.major) {
          if (value is! Map) throw const FormatException();
          final grade = '${value['${prefix}NJ'] ?? ''}'.trim();
          final college = '${value['${prefix}YX'] ?? ''}'.trim();
          final name = '${value['${prefix}ZYMC'] ?? ''}'.trim();
          if (grade.isEmpty || college.isEmpty || name.isEmpty) continue;
          (majors[(grade, college)] ??= []).add(
            DictEntry(code: code, name: name),
          );
        } else {
          final name = value.toString().trim();
          if (name.isNotEmpty) entries.add(DictEntry(code: code, name: name));
        }
      }
    } on FormatException {
      throw AppError(
        AppErrorKind.schemaOrRedirect,
        message: '${field.label}列表格式异常，请重试',
      );
    }
    if (field == CourseFacet.grade) {
      entries.sort((a, b) => b.code.compareTo(a.code));
    }
    return ProgramOptions._(entries, majors);
  }
}
