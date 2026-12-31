import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/data/course_advisor.dart';
import 'package:nwafu_bksxk/data/course_service.dart';
import 'package:nwafu_bksxk/data/degree_audit.dart';
import 'package:nwafu_bksxk/data/edu_models.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/data/plan_courses.dart';

const _category = '艺术鉴赏与审美体验-2025版';
const _credits = CreditInfo(
  needCredit: 25,
  spCourseDescription:
      '$_category：【要求学分：1.5-2】【已修学分：0.5】，'
      '第二类：【要求学分：2-】【已修学分：0】，'
      '第三类：【要求学分：1】【已修学分：2】，'
      '第四类：【要求学分：1-2】，'
      '第五类：【要求学分：-3】【已修学分：0】，'
      '第六类：【要求学分：3-1】【已修学分：0】',
);

Map<String, dynamic> _class(
  String id, [
  Map<String, dynamic> fields = const {},
]) => {
  'teachingClassID': id,
  'courseNumber': id,
  'courseName': '课$id',
  'credit': '1',
  'publicCourseTypeName': _category,
  'classCapacity': '20',
  'numberOfSelected': '10',
  'isConflict': '0',
  ...fields,
};

List<CourseSuggestion> _suggest(
  List<Map<String, dynamic>> classes, {
  CourseKind kind = CourseKind.xgxk,
  DegreePlan? plan,
  List<GradeRecord> grades = const [],
  List<TeachingClass> selected = const [],
  bool volunteer = false,
  CreditInfo credits = _credits,
}) => suggestCourses(
  kind: kind,
  batchCode: 'B',
  volunteerRound: volunteer,
  rows: CourseService.rowsFromJson(classes),
  selected: selected,
  publicGaps: credits.requirements.map(PublicCreditGap.new).toList(),
  plan: plan,
  grades: grades,
);

DegreePlan _plan(List<DegreeGroup> groups, {String kind = '主修'}) => DegreePlan(
  id: kind,
  name: '计划',
  kind: kind,
  goal: 120,
  earned: 60,
  groups: groups,
);

DegreeGroup _group(
  String name, {
  String id = 'group',
  String nature = '',
  double? selected,
  bool passed = false,
  List<DegreeGroup>? children,
}) => DegreeGroup(
  id: id,
  parentId: '-1',
  name: name,
  goal: 3,
  earned: 1,
  nature: nature,
  passed: passed,
  selected: selected,
  children: children,
);

void main() {
  test('next regular semester follows the school year, not a browsed term', () {
    expect(planSemester('2025', '2026-2027-1', next: true), 4);
    expect(planSemester('2025级', '2026-2027-2', next: true), 5);
    expect(planSemester('2025', '2026-2027-3', next: true), 5);
    expect(planSemester('2025', '2026-2027-3'), isNull);
    expect(planSemester('2025', '2026-2027-2'), 4);
    expect(planSemester('2025', '2026-2028-1'), isNull);
    expect(planSemester('', '2026-2027-2'), isNull);
    expect(planSemester('2025', 'batch:X'), isNull);
  });

  test(
    'plan checklist prioritizes unmet requirements, not names or open seats alone',
    () {
      PlanCourse course(String id, String group, [String term = '4']) =>
          PlanCourse.fromRow({
            'KCH': id,
            'KCM': '同名课',
            'KZH': group,
            'XDXQ': term,
          });
      final plan = _plan([
        _group('核心', id: 'core', nature: '必修'),
        _group('专业', id: 'elective', nature: '选修'),
        _group('已满', id: 'done', passed: true),
      ]);
      final classes = CourseService.rowsFromJson([
        _class('Z', {'numberOfSelected': 20}),
        _class('conflict', {'courseNumber': 'Z', 'isConflict': '1'}),
        _class('wrong', {'courseNumber': 'Z', 'electiveBatchCode': 'X'}),
        _class('D', {'chooseVolunteer': '1'}),
        _class('A', {'isConflict': null}),
        _class('better', {'courseNumber': 'A', 'numberOfSelected': 16}),
        _class('other', {'courseName': '同名课'}),
      ]);
      final picks = semesterPicks(
        plan: plan,
        semester: 4,
        batch: ElectiveBatch.fromJson({'code': 'B'}),
        courses: [
          course('A', 'elective', '3,4'),
          course('A', 'elective'),
          course('B', 'done'),
          course('C', 'core', '3'),
          course('D', 'core'),
          course('E', 'core'),
          course('F', 'core'),
          course('G', 'none'),
          course('Z', 'core'),
        ],
        grades: const [
          GradeRecord(
            termCode: '2025-2026-1',
            termName: '秋',
            courseName: '同名课',
            courseCode: 'E',
            credit: 1,
            scoreText: '通过',
          ),
        ],
        selected: [TeachingClass.fromJson(_class('F'))],
        offers: {
          CourseKind.fankc: classes,
          CourseKind.tjkc: classes,
          CourseKind.qxkc: CourseService.rowsFromJson([_class('G')]),
        },
      );
      expect(picks.map((p) => p.course.code), ['Z', 'A', 'G']);
      expect(picks.first.matches, isEmpty);
      expect(picks.first.blocked, containsAll(['时间冲突', '已满', '不可选']));
      expect(picks[1].matches.map((m) => m.tc.teachingClassId), [
        'better',
        'A',
      ]);
      expect(picks.last.matches, isEmpty);
    },
  );

  test(
    'matching identities must be nonempty and exact; use only the right plan',
    () {
      expect(sameStudent(' ', ''), isFalse);
      expect(sameStudent('001', '1'), isFalse);
      expect(sameStudent('001', '001'), isTrue);
      final major = _plan([]);
      final minor = _plan([], kind: '辅修');
      expect(planFor([minor, major], CourseKind.fxkc), minor);
      expect(planFor([minor, major], CourseKind.xgxk), major);
      expect(planFor([major, _plan([])], CourseKind.fankc), isNull);
      expect(planFor([minor], CourseKind.fankc), isNull);
    },
  );

  test(
    'credit ranges use minimum, never selected-credit total or unknowns',
    () {
      final categories = _credits.requirements
          .map(PublicCreditGap.new)
          .toList();
      expect(categories.map((g) => g.missing), [1, 2, 0, null, null, null]);
      expect(categories.first.room, 1.5);
      expect(categories[1].room, isNull);
    },
  );

  test(
    'audit ignores passed branches, parent totals and selected coverage',
    () {
      final child = _group('实验', id: 'child', selected: 2);
      final plan = _plan([
        _group('父课组', children: [child]),
        _group(
          '已通过',
          id: 'parent',
          passed: true,
          children: [_group('实践', id: 'other')],
        ),
      ]);
      expect(planGaps(plan), [child]);
      final suggestions = _suggest(
        [
          _class('A', {
            'publicCourseTypeName': null,
            'courseGroupCode': 'child',
          }),
          _class('B', {'publicCourseTypeName': null, 'courseTypeName': '实践'}),
        ],
        plan: plan,
        kind: CourseKind.fankc,
      );
      expect(suggestions, isEmpty);
    },
  );

  test(
    'same course: only matching non-conflicting classes, not first row metadata',
    () {
      final result = _suggest([
        _class('full', {'courseNumber': 'C', 'numberOfSelected': 20}),
        _class('other', {'courseNumber': 'C', 'publicCourseTypeName': '第三类'}),
        _class('empty', {'courseNumber': 'C', 'publicCourseTypeName': null}),
        _class('older', {'publicCourseTypeName': '艺术鉴赏与审美体验-2022版'}),
        _class('excess', {'credit': '2'}),
        _class('blocked', {'canSelect': '0'}),
        _class('conflict', {'isConflict': '1'}),
        _class('message', {'conflictDesc': '第3节冲突'}),
        _class('other-batch', {'electiveBatchCode': 'OLD'}),
        _class('lab', {'isTest': '1'}),
        _class('ok', {'courseNumber': 'C'}),
      ]);
      expect(result.single.teachingClass.teachingClassId, 'ok');
      expect(result.single.gap, 1);
    },
  );

  test(
    'do not assign ambiguous editions, completed groups or generic nature',
    () {
      final result = _suggest(
        [
          _class('A', {'publicCourseTypeName': '艺术鉴赏与审美体验'}),
        ],
        credits: const CreditInfo(
          spCourseDescription:
              '$_category：【要求学分：1】【已修学分：0】，'
              '艺术鉴赏与审美体验-2020版：【要求学分：1】【已修学分：1】',
        ),
      );
      expect(result, isEmpty);
      final plan = _plan([
        _group('选修'),
        _group('实践', id: 'P', passed: true),
        _group('专业教育', id: 'E'),
      ]);
      final byGroup = _suggest(
        [
          _class('A', {'publicCourseTypeName': null, 'courseTypeName': '选修'}),
          _class('B', {'publicCourseTypeName': null, 'courseGroupCode': 'P'}),
          _class('C', {'publicCourseTypeName': null, 'courseTypeName': '专业教育'}),
        ],
        kind: CourseKind.fankc,
        plan: plan,
      );
      expect(byGroup.single.teachingClass.teachingClassId, 'C');
      expect(byGroup.single.gap, 2);
    },
  );

  test(
    'open audit category without an edition can match a versioned public label',
    () {
      final result = _suggest(
        [_class('course')],
        credits: CreditInfo.empty,
        plan: _plan([_group('艺术鉴赏与审美体验')]),
      );
      expect(result.single.reason, '课组 · 艺术鉴赏与审美体验');
      expect(result.single.gap, 2);
    },
  );

  test(
    'exclude passed, equivalent, selected and held courses, not a failed attempt',
    () {
      GradeRecord grade(String code, String name, {bool passed = true}) =>
          GradeRecord(
            termCode: '2025',
            termName: '秋',
            courseCode: code,
            courseName: name,
            credit: 1,
            passed: passed,
            scoreText: passed ? '80' : '50',
          );
      final result = _suggest(
        [
          _class('pass'),
          _class('equivalent', {'sameCourseNumber': 'pass'}),
          _class('byTitle'),
          _class('selected'),
          _class('other', {'courseNumber': 'held'}),
          _class('held', {'chooseVolunteer': '1'}),
          _class('failed'),
        ],
        grades: [
          grade('pass', '改名前课程'),
          grade('', '【本】课byTitle'),
          grade('failed', '课failed', passed: false),
        ],
        selected: [
          TeachingClass.fromJson({'courseNumber': 'selected'}),
        ],
      );
      expect(result.single.teachingClass.teachingClassId, 'failed');
    },
  );

  test(
    'rank reliable evidence then closest fit; label unknowns rather than claim seats',
    () {
      final result = _suggest([
        _class('unchecked', {'isConflict': null}),
        _class('unknown', {'numberOfSelected': null}),
        _class('over', {'credit': 1.5, 'classCapacity': 100}),
        _class('fit'),
      ]);
      expect(result.map((s) => s.teachingClass.teachingClassId), [
        'fit',
        'over',
        'unknown',
        'unchecked',
      ]);
      expect(result.last.conflictChecked, isFalse);
      expect(result[2].seats, isNull);
    },
  );

  test(
    'confirmed courses limit further suggestions without treating volunteers as earned',
    () {
      final selected = [TeachingClass.fromJson(_class('inProgress'))];
      expect(_suggest([_class('other')], selected: selected), isEmpty);
      final result = _suggest(
        [
          _class('other', {'numberOfFirstVolunteer': '3'}),
        ],
        selected: selected,
        volunteer: true,
      );
      expect(result.single.gap, 1);
    },
  );

  test(
    'volunteer counts, not normal seat counts, determine first-choice availability',
    () {
      final result = _suggest([
        _class('A', {'numberOfFirstVolunteer': '20'}),
        _class('B', {'numberOfFirstVolunteer': '16', 'numberOfSelected': '20'}),
      ], volunteer: true);
      expect(result.single.teachingClass.teachingClassId, 'B');
      expect(result.single.seats, 4);
      expect(_suggest([_class('A')], kind: CourseKind.qxkc), isEmpty);
    },
  );
}
