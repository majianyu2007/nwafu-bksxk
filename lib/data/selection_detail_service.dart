/// Read-only drill-downs used by the official grablessons, jssimple and
/// scoredetail pages. A service belongs to one account and one elective batch.
library;

import 'dart:convert';

import '../core/errors.dart';
import 'api_client.dart';
import 'models.dart';

String _text(Object? value) => switch (value) {
  final String s => s.trim(),
  final num n => n.toString(),
  _ => '',
};

/// queryjxb.teacherNameList and queryCourse.teacherName use the same
/// name|staff code|homepage tuple, sometimes repeated for each time slot.
/// Neither the staff code nor the untrusted URL is a display field.
class CourseTeacher {
  const CourseTeacher._(this.label, this._code);

  final String label;
  final String _code;

  static Iterable<CourseTeacher> fromClass(TeachingClass tc) {
    final teachers = <String, CourseTeacher>{};
    for (final key in const ['teacherNameList', 'teacherName']) {
      final raw = tc.raw[key];
      if (raw is! String || !raw.contains('|')) continue;
      for (final entry in raw.split(',')) {
        final fields = entry.split('|');
        if (fields.length < 2) continue;
        final name = fields.first.trim();
        final code = fields[1].trim();
        if (name.isEmpty || code.isEmpty || code == 'null' || code == '-') {
          continue;
        }
        teachers.putIfAbsent(code, () => CourseTeacher._(name, code));
      }
      if (teachers.isNotEmpty) break;
    }
    return teachers.values;
  }
}

typedef CoursePlan = ({
  String cohort,
  String type,
  String nature,
  String department,
});

typedef SelectionScore = ({
  String courseNumber,
  String courseName,
  String credit,
  String score,
  String retakeType,
});

class SelectionDetailService {
  SelectionDetailService(
    this._client, {
    required this.studentCode,
    required this.batchCode,
  });

  final ApiClient _client;
  final String studentCode;
  final String batchCode;

  static const planPageSize = 10;

  Future<({List<CoursePlan> rows, int totalCount})> plans(
    String courseNumber,
    int page,
  ) async {
    final result = await _client.postForm(
      '/sys/xsxkapp/elective/course/kcssfa.do',
      {
        'querySetting': jsonEncode({
          'data': {
            'studentCode': studentCode,
            'electiveBatchCode': batchCode,
            'courseNumber': courseNumber,
          },
          'pageSize': '$planPageSize',
          'pageNumber': '$page',
        }),
      },
    );
    if (!result.ok) {
      throw AppError.fromBusiness(result.code, '课程所属方案暂不可用');
    }
    final rows = <CoursePlan>[];
    for (final row in result.dataList.whereType<Map>()) {
      // Despite the field name, the school renders campusName as a cohort.
      final cohort = _text(row['campusName']);
      final type = _text(row['type']);
      final nature = _text(row['courseNatureName']);
      final department = _text(row['departmentName']);
      if (cohort.isEmpty &&
          type.isEmpty &&
          nature.isEmpty &&
          department.isEmpty) {
        continue;
      }
      rows.add((
        cohort: cohort,
        type: type,
        nature: nature,
        department: department,
      ));
    }
    return (rows: rows, totalCount: result.totalCount);
  }

  /// Only expose reviewed professional fields. Never pass the raw personnel
  /// record, staff number, profile URL, photo or server error text to the UI.
  Future<Map<String, String>> teacher(CourseTeacher teacher) async {
    final result = await _client.getJson(
      '/sys/xsxkapp/publicinfo/queryjzg.do',
      auth: false,
      addTimestamp: false,
      query: {'jsh': teacher._code},
    );
    if (!result.ok) {
      throw AppError.fromBusiness(result.code, '教师详情暂不可用');
    }
    final data = result.data;
    if (data is! Map) return const {};
    const labels = {
      'NAME': '姓名',
      'JOB_TITLE': '职称',
      'COMPANY_NAME': '学院',
      'FACULTY_NAME': '系所',
      'TUTOR_TYPE': '导师类型',
      'START_DATE': '统计开始',
      'END_DATE': '统计结束',
      'UNDERGRADUATE_TOTAL_TEACH_TIME': '本科授课学时',
      'GRADUATE_TOTAL_TEACH_TIME': '研究生授课学时',
      'DESIGN_GUIDANCE_TOTAL_CNT': '毕业设计指导',
      'WORKS_TEXTBOOK_TOTAL_CNT': '著作教材',
      'EDU_REFORM_PROJECT_TOTAL_CNT': '教改项目',
      'TEACH_THESIS_TOTAL_CNT': '教研论文',
      'TEACH_AWARDS_TOTAL_CNT': '教学获奖',
      'EXCELLENT_COURSE_TOTAL_CNT': '精品课程',
      'TEACH_COMPETE_TOTAL_CNT': '教学竞赛',
      'TEACH_TEAMS_TOTAL_CNT': '教学团队',
      'PERIODICAL_THESIS_TOTAL_CNT': '期刊论文',
      'SCIENTIFIC_AWARDS_TOTAL_CNT': '科研获奖',
      'ACADEMIC_CONFERENCE_TOTAL_CNT': '学术会议',
      'SOCIETY_HONOR_TOTAL_CNT': '社会荣誉',
    };
    final fields = <String, String>{};
    for (final entry in labels.entries) {
      final value = _text(data[entry.key]);
      if (value.isNotEmpty) fields[entry.value] = value;
    }
    return fields;
  }

  /// xscj returns all terms in one response. Keep attempts separate, including
  /// zero marks and textual grades, and do not persist them in the course cache.
  Future<Map<String, List<SelectionScore>>> scores() async {
    final result = await _client.postForm('/sys/xsxkapp/student/xscj.do', {
      'electiveBatchCode': batchCode,
      'studentCode': studentCode,
    });
    if (!result.ok) {
      throw AppError.fromBusiness(
        result.code,
        result.msg.contains('成绩菜单未开放') ? '选课系统的成绩菜单未开放' : '选课系统暂时无法提供成绩',
      );
    }
    final terms = <String, List<SelectionScore>>{};
    for (final row in result.dataList.whereType<Map>()) {
      final number = _text(row['courseNumber']);
      final name = _text(row['courseName']);
      if (number.isEmpty && name.isEmpty) continue;
      final term = _text(row['schoolTermName']);
      (terms[term.isEmpty ? '未标明学期' : term] ??= []).add((
        courseNumber: number,
        courseName: name,
        credit: _text(row['credit']),
        score: _text(row['score']),
        retakeType: _text(row['retakeTypeName']),
      ));
    }
    return terms;
  }
}
