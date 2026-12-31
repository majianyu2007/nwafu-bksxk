import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/api_client.dart';
import 'package:nwafu_bksxk/data/course_facets.dart';
import 'package:nwafu_bksxk/data/course_service.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/ui/courses_controller.dart';

class _Dictionaries implements ApiClient {
  _Dictionaries(this.responses);
  final Map<String, String> responses;

  @override
  Future<ApiResult> getJson(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
    bool addTimestamp = true,
    bool allowRelogin = true,
  }) async {
    expect(auth, isTrue);
    expect(addTimestamp, isTrue);
    return ApiResult.fromJson({'code': '1', 'msg': responses[path]!});
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const choices = {
    CourseFacet.nature: DictEntry(code: '01', name: '必修'),
    CourseFacet.type: DictEntry(code: '03', name: '专业课'),
    CourseFacet.grade: DictEntry(code: '2026', name: '2026级'),
    CourseFacet.college: DictEntry(code: 'A', name: '农学院'),
    CourseFacet.major: DictEntry(code: '09', name: '农学'),
    CourseFacet.retake: DictEntry(code: '2', name: '重修'),
    CourseFacet.publicCategory: DictEntry(code: '06', name: '美育'),
    CourseFacet.section: DictEntry(code: '04', name: '艺术'),
  };

  test('live filters match token order and never leak across tabs', () {
    for (final kind in [CourseKind.tjkc, CourseKind.fankc, CourseKind.tykc]) {
      expect(courseQueryContent(kind, '数学', choices), 'KCLB:03,KCXZ:01,数学');
    }
    expect(
      courseQueryContent(CourseKind.cxkc, '', choices),
      'CXCKLX:2,KCLB:03,KCXZ:01,',
    );
    expect(
      courseQueryContent(CourseKind.fawkc, '', choices),
      'ZXZY:09,ZXYX:A,ZXNJ:2026,KCLB:03,KCXZ:01,',
    );
    expect(
      courseQueryContent(CourseKind.fxkc, '植物', choices),
      'FXZY:09,FXYX:A,FXNJ:2026,KCLB:03,KCXZ:01,植物',
    );
    expect(
      courseQueryContent(CourseKind.xgxk, '', choices),
      'XGXKLBDM:06,KCBK:04',
    );
    expect(
      courseQueryContent(CourseKind.xgxk, '绘画', choices),
      '绘画,XGXKLBDM:06,KCBK:04',
    );
    expect(courseQueryContent(CourseKind.qxkc, '大学英语', choices), '大学英语');
  });

  for (final (kind, prefix) in [
    (CourseKind.fawkc, 'ZX'),
    (CourseKind.fxkc, 'FX'),
  ]) {
    test(
      '$prefix dictionaries use both parents and clear a stale major',
      () async {
        final path = '/sys/xsxkapp/publicinfo/${prefix.toLowerCase()}';
        final client = _Dictionaries({
          '$path/nj.do': '{"2025":"2025级","2026":"2026级"}',
          '$path/yx.do': '{"A":"农学院"}',
          '$path/zy.do': jsonEncode({
            for (final (code, grade, college) in [
              ('09', 2026, 'A'),
              ('10', 2025, 'A'),
              ('11', 2026, 'B'),
            ])
              code: {
                '${prefix}NJ': grade,
                '${prefix}YX': college,
                '${prefix}ZYMC': '专业$code',
              },
          }),
        });
        final grades = await ProgramOptions.fetch(
          client,
          kind,
          CourseFacet.grade,
        );
        final colleges = await ProgramOptions.fetch(
          client,
          kind,
          CourseFacet.college,
        );
        final majors = await ProgramOptions.fetch(
          client,
          kind,
          CourseFacet.major,
        );
        final year = grades.entries.first;
        final college = colleges.entries.single;
        final major = majors.majorsFor(year.code, college.code).single;
        expect(major.name, '专业09');
        expect(majors.majorsFor('2025', 'B'), isEmpty);
        final selected = const CourseFilters()
            .select(CourseFacet.grade, year)
            .select(CourseFacet.college, college)
            .select(CourseFacet.major, major);
        final changed = selected.select(CourseFacet.grade, grades.entries.last);
        expect(
          courseQueryContent(kind, '', changed.official),
          '${prefix}YX:A,${prefix}NJ:2025,',
        );
        final cleared = selected.select(CourseFacet.college, null);
        expect(
          courseQueryContent(kind, '', cleared.official),
          '${prefix}NJ:2026,',
        );
        expect(selected.official[CourseFacet.major]?.code, '09');
      },
    );
  }

  test(
    'an invalid dictionary is not reported as no available majors',
    () async {
      final client = _Dictionaries({
        '/sys/xsxkapp/publicinfo/zx/zy.do': 'not JSON',
      });
      await expectLater(
        ProgramOptions.fetch(client, CourseKind.fawkc, CourseFacet.major),
        throwsA(
          isA<AppError>().having(
            (e) => e.kind,
            'kind',
            AppErrorKind.schemaOrRedirect,
          ),
        ),
      );
    },
  );

  test(
    'availability requires known round-specific seats, even for held classes',
    () {
      final rows = CourseService.rowsFromJson([
        for (final (id, selected, volunteers) in [
          ('regular', '1', '5'),
          ('volunteer', '6', '3'),
          ('bothUnknown', null, null),
          ('held', '5', '5'),
          ('noCapacity', '0', '0'),
        ])
          {
            'courseNumber': 'A',
            'teachingClassID': id,
            if (id != 'noCapacity') 'classCapacity': '5',
            'numberOfSelected': selected,
            'numberOfFirstVolunteer': volunteers,
            'isChoose': id == 'held' ? '1' : '0',
          },
      ]);
      final regular = CoursesState(
        rows: rows,
        filters: const CourseFilters(onlyAvailable: true),
      );
      expect(
        regular.filteredRows.single.teachingClasses.single.teachingClassId,
        'regular',
      );
      final volunteer = regular.copyWith(volunteerRound: true);
      expect(
        volunteer.filteredRows.single.teachingClasses.single.teachingClassId,
        'volunteer',
      );
    },
  );

  test('no-conflict means explicitly clear, not absent or contradictory', () {
    final rows = CourseService.rowsFromJson([
      for (final flag in ['0', '1', null, '2', ''])
        {'courseNumber': 'A', 'teachingClassID': 'id$flag', 'isConflict': flag},
      {
        'courseNumber': 'A',
        'teachingClassID': 'conflict',
        'isConflict': '0',
        'conflictDesc': '时间冲突',
      },
    ]);
    final state = CoursesState(
      rows: rows,
      filters: const CourseFilters(hideConflict: true),
    );
    expect(
      state.visibleRows.single.teachingClasses.single.teachingClassId,
      'id0',
    );
  });

  test('local catalogue facets intersect on one class, not the group head', () {
    final rows = CourseService.rowsFromJson([
      for (final (id, department, category, creditType) in [
        ('1', '农学院', '科学', '甲'),
        ('2', '理学院', '科普', '乙'),
        ('3', '理学院', '科普', null),
      ])
        {
          'courseNumber': 'A',
          'teachingClassID': id,
          'departmentName': department,
          'publicCourseTypeName': category,
          'XFLB': creditType,
          'credit': '1.5',
        },
    ]);
    final state = CoursesState(kind: CourseKind.qxkc, rows: rows);
    expect(state.creditTypes, ['甲', '乙']);
    expect(state.departments, ['农学院', '理学院']);
    expect(state.publicTypes, ['科学', '科普']);
    const filters = CourseFilters(
      department: '理学院',
      publicType: '科普',
      creditType: '乙',
      credit: '1.5',
    );
    expect(
      state
          .copyWith(filters: filters)
          .visibleRows
          .single
          .teachingClasses
          .single
          .teachingClassId,
      '2',
    );
    expect(
      state.copyWith(filters: filters.copyWith(creditType: '甲')).visibleRows,
      isEmpty,
    );
  });
}
