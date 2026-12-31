import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/degree_providers.dart';
import 'package:nwafu_bksxk/app/edu_providers.dart';
import 'package:nwafu_bksxk/app/monitor_providers.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/data/course_service.dart';
import 'package:nwafu_bksxk/data/degree_audit.dart';
import 'package:nwafu_bksxk/data/edu_models.dart';
import 'package:nwafu_bksxk/data/info_service.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/data/plan_courses.dart';
import 'package:nwafu_bksxk/ui/course_advisor_sheet.dart';
import 'package:nwafu_bksxk/ui/courses_controller.dart';
import 'package:nwafu_bksxk/ui/courses_page.dart';
import 'package:nwafu_bksxk/ui/home_page.dart';
import 'package:nwafu_bksxk/ui/selected_page.dart';
import 'package:nwafu_bksxk/ui/semester_advisor.dart';
import 'package:nwafu_bksxk/ui/teaching_class_tile.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/edu_fixtures.dart';

class _Info implements InfoService {
  @override
  Future<Map<String, List<DictEntry>>> fetchDictionary() async => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Offers implements CourseService {
  @override
  Future<List<CourseRow>> fetchCourses({
    required CourseKind kind,
    required String studentCode,
    required String campus,
    required String batchCode,
    String queryContent = '',
    int firstPageSize = 1000,
    int maxPages = 50,
  }) async => CourseService.rowsFromJson([
    if (kind == CourseKind.fankc &&
        (queryContent.isEmpty || queryContent == 'CS4'))
      {
        'teachingClassID': 'lab4',
        'courseName': '编译原理',
        'courseNumber': 'CS4',
        'credit': '3',
        'teacherName': '王老师',
        'isConflict': '0',
        'classCapacity': '45',
        'numberOfSelected': '32',
      },
  ]);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Courses extends CoursesController {
  _Courses(super.ref, super.accountId) {
    state = CoursesState(
      kind: CourseKind.xgxk,
      loadedOnce: true,
      rows: CourseService.rowsFromJson([
        for (final code in ['A', 'B'])
          {
            'teachingClassID': 'class-$code',
            'courseName': '艺术课$code',
            'courseNumber': code,
            'credit': '1',
            'teacherName': '教师$code',
            'isConflict': '0',
            'publicCourseTypeName': '艺术-2025版',
            'classCapacity': '10',
            'numberOfSelected': '5',
          },
      ]),
    );
  }

  @override
  Future<void> load() async {
    final rows = await _Offers().fetchCourses(
      kind: state.kind,
      queryContent: state.query,
      studentCode: accountId,
      campus: '1',
      batchCode: 'B',
    );
    state = state.copyWith(rows: rows, loadedOnce: true);
  }

  @override
  String watchIdFor(TeachingClass tc) => tc.teachingClassId;
}

Future<ProviderContainer> _open(
  WidgetTester tester,
  Size size, {
  String student = '001',
  bool openAdvisor = true,
  String round = '2026-2027-2',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  SharedPreferences.setMockInitialValues({});
  final storage = MemoryEduStorage(await SharedPreferences.getInstance());
  await storage.setEduAccount(const EduAccount(username: '001').encode());
  await storage.setEduDegreeAudit(
    '001',
    DegreeAudit(
      plans: const [
        DegreePlan(
          id: 'P',
          kind: '主修',
          name: '甲的培养方案',
          goal: 150,
          earned: 40,
          cohort: '2025',
        ),
      ],
      syncedAt: DateTime(2026, 9, 1),
    ).encode(),
  );
  await storage.setEduGrades(
    '001',
    GradeBook(
      records: const [
        GradeRecord(
          termCode: '2025-2026-1',
          termName: '秋',
          courseName: '艺术课A',
          courseCode: 'A',
          credit: 1,
          scoreText: '80',
        ),
      ],
      summary: const GradeSummary(),
      syncedAt: DateTime(2026, 9, 1),
    ).encode(),
  );
  final container = ProviderContainer(
    overrides: [
      storageProvider.overrideWithValue(storage),
      advisingTermProvider.overrideWith((ref) async => '2026-2027-1'),
      courseServiceProvider.overrideWithValue(_Offers()),
      planCoursesProvider.overrideWith(
        (ref, id) => Stream.value((
          data: PlanCourses([
            for (final (code, title, terms, nature) in [
              ('A', '已经通过的课程', '4', '必修'),
              ('B', '艺术课B', '3,4', '选修'),
              ('CS4', '编译原理', '4', '必修'),
              ('CS5', '计算机网络', '5', '必修'),
              ('CS6', '专业实习', '4', '必修'),
            ])
              PlanCourse.fromRow({
                'KCH': code,
                'KCM': title,
                'XDXQ': terms,
                'KCXZDM_DISPLAY': nature,
                'XF': code == 'B' ? 1 : 3,
              }),
          ], DateTime(2026, 12, 1)),
          loading: false,
          error: null,
        )),
      ),
      activeAccountIdProvider.overrideWith((ref) => student),
      sessionProvider.overrideWith(
        (ref) => SessionState(
          phase: AuthPhase.loggedIn,
          student: StudentInfo(
            studentCode: ref.watch(activeAccountIdProvider)!,
            name: '学生',
            campus: '1',
          ),
          activeBatch: ElectiveBatch.fromJson({
            'code': 'B',
            'canSelect': '1',
            'schoolTerm': round,
          }),
        ),
      ),
      coursesOfProvider.overrideWith((ref, id) => _Courses(ref, id)),
      publicInfoServiceProvider.overrideWithValue(_Info()),
      sysParamsProvider.overrideWith((ref) async => SysParams.empty),
      watchesProvider.overrideWithValue(const []),
      selectedCoursesProvider.overrideWith((ref) async => const []),
      creditInfoProvider.overrideWith(
        (ref) async => const CreditInfo(
          spCourseDescription: '艺术-2025版：【要求学分：1-2】【已修学分：0】',
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: CoursesPage())),
    ),
  );
  await tester.pumpAndSettle();
  if (!openAdvisor) return container;
  await tester.tap(find.byType(CourseAdvisorButton));
  await tester.pumpAndSettle();
  return container;
}

void main() {
  for (final size in [const Size(635, 832), const Size(320, 480)]) {
    testWidgets('compact query keeps results visible at $size', (tester) async {
      await _open(tester, size, openAdvisor: false);
      final first = find.text('艺术课A');
      expect(tester.getTopLeft(first).dy, lessThan(150));
      expect(find.text('有余量'), findsNothing);
      await tester.tap(find.byTooltip('筛选课程'));
      await tester.pumpAndSettle();
      expect(find.text('有余量'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      await tester.showKeyboard(find.byType(TextField));
      tester.view.viewInsets = FakeViewPadding(bottom: size.height * .42);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(first.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
    'next semester opens the matching class in its own selection tab',
    (tester) async {
      final container = await _open(tester, const Size(375, 812));
      expect(find.text('第 4 学期 · 下学期 · 当前轮次'), findsOneWidget);
      expect(find.text('已经通过的课程'), findsNothing);
      expect(find.text('计算机网络'), findsNothing);
      expect(find.textContaining('余 13'), findsOneWidget);
      expect(find.textContaining('本轮未匹配到教学班'), findsOneWidget);
      await tester.tap(find.text('编译原理'));
      await tester.pumpAndSettle();
      expect(container.read(coursesStateProvider).kind, CourseKind.fankc);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'CS4',
      );
      final tile = tester.widget<TeachingClassTile>(
        find.byType(TeachingClassTile),
      );
      expect(tile.teachingClass.teachingClassId, 'lab4');
    },
  );

  testWidgets(
    'other round previews only and changing targets does not reuse its classes',
    (tester) async {
      final container = await _open(
        tester,
        const Size(320, 568),
        round: '2026-2027-1',
      );
      expect(find.textContaining('当前轮次是第 3 学期'), findsOneWidget);
      expect(find.textContaining('余 13'), findsNothing);
      await tester.tap(find.text('第 4 学期 · 下学期'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('第 3 学期 · 当前轮次').last);
      await tester.pumpAndSettle();
      expect(find.textContaining('1 个候选班'), findsOneWidget);
      expect(find.text('编译原理'), findsNothing);
      container.read(activeAccountIdProvider.notifier).state = '002';
      await tester.pumpAndSettle();
      expect(find.textContaining('账号、轮次或课程类别已切换'), findsOneWidget);
      expect(find.byType(SemesterAdvisor), findsNothing);
    },
  );

  testWidgets('phone: open the recommended class, not a passed course', (
    tester,
  ) async {
    await _open(tester, const Size(375, 812));
    await tester.tap(find.text('学分缺口'));
    await tester.pumpAndSettle();
    expect(find.text('甲的培养方案'), findsOneWidget);
    expect(find.textContaining('总量还差 110'), findsOneWidget);
    expect(find.text('艺术课A  1 学分'), findsNothing);
    final match = find.text('艺术课B  1 学分');
    await tester.ensureVisible(match);
    await tester.tap(match);
    await tester.pumpAndSettle();
    final tile = tester.widget<TeachingClassTile>(
      find.byType(TeachingClassTile),
    );
    expect(tile.teachingClass.teachingClassId, 'class-B');
    expect(find.byTooltip('详情'), findsOneWidget);
  });

  testWidgets(
    'desktop: independent identity and tab switch never expose other audit',
    (tester) async {
      final container = await _open(
        tester,
        const Size(1200, 800),
        student: '002',
      );
      expect(find.text('甲的培养方案'), findsNothing);
      expect(find.textContaining('未使用培养方案和成绩'), findsOneWidget);
      expect(find.textContaining('2 个候选班'), findsOneWidget);
      container.read(activeAccountIdProvider.notifier).state = '001';
      await tester.pumpAndSettle();
      expect(find.textContaining('账号、轮次或课程类别已切换'), findsOneWidget);
      expect(find.text('甲的培养方案'), findsNothing);
      expect(find.byType(ExpansionTile), findsNothing);
    },
  );
}
