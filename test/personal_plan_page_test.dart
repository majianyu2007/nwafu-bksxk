import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/degree_providers.dart';
import 'package:nwafu_bksxk/app/edu_providers.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/data/degree_audit.dart';
import 'package:nwafu_bksxk/data/edu_models.dart';
import 'package:nwafu_bksxk/data/plan_courses.dart';
import 'package:nwafu_bksxk/ui/personal_plan_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/edu_fixtures.dart';

void main() {
  testWidgets(
    'semester view filters requirements and matches passed courses by code',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(340, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final storage = MemoryEduStorage(await SharedPreferences.getInstance());
      await storage.setEduAccount(
        const EduAccount(username: 'fixture').encode(),
      );
      await storage.setEduDegreeAudit(
        'fixture',
        DegreeAudit(
          plans: [
            DegreePlan(
              id: 'A',
              name: '主修培养方案',
              goal: 150,
              earned: 42,
              groups: [
                DegreeGroup(
                  id: 'G',
                  parentId: '-1',
                  name: '专业基础',
                  nature: '必修',
                ),
              ],
            ),
          ],
          syncedAt: DateTime(2026, 9),
        ).encode(),
      );
      await storage.setEduGrades(
        'fixture',
        GradeBook(
          records: const [
            GradeRecord(
              termCode: '2025-2026-1',
              termName: '秋',
              courseName: '数学',
              courseCode: 'A1',
              credit: 3,
              scoreText: '合格',
            ),
          ],
          summary: const GradeSummary(),
          syncedAt: DateTime(2026, 9),
        ).encode(),
      );
      final data = PlanCourses([
        PlanCourse.fromRow({
          'KCH': 'A1',
          'KCM': '高等数学',
          'XDXQ': '1',
          'KCXZDM_DISPLAY': '必修',
          'XF': '3',
        }),
        PlanCourse.fromRow({
          'KCH': 'B2',
          'KCM': '软件工程',
          'XDXQ': '2',
          'KZH': 'G',
          'XF': '2.5',
        }),
        PlanCourse.fromRow({
          'KCH': 'C3',
          'KCM': '艺术鉴赏',
          'XDXQ': '1,2',
          'KCXZDM_DISPLAY': '选修',
          'XF': '1',
        }),
        PlanCourse.fromRow({
          'KCH': 'D4',
          'KCM': '实践训练',
          'XDXQ': null,
          'XF': '2',
        }),
      ], DateTime(2026, 9));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(storage),
            planCoursesProvider.overrideWith(
              (ref, id) =>
                  Stream.value((data: data, loading: false, error: null)),
            ),
          ],
          child: const MaterialApp(home: PersonalPlanPage(planId: 'A')),
        ),
      );
      await tester.tap(find.text('学期课程'));
      await tester.pumpAndSettle();
      expect(find.text('第 1 学期 · 2 门'), findsOneWidget);
      expect(find.text('第 2 学期 · 2 门'), findsOneWidget);
      expect(
        find.textContaining('B2 · 必修（课组） · 2.5 学分 · 专业基础'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilterChip, '隐藏已通过'));
      await tester.pumpAndSettle();
      expect(find.text('高等数学'), findsNothing);
      expect(find.text('软件工程'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilterChip, '仅必修'));
      await tester.pumpAndSettle();
      expect(find.text('艺术鉴赏'), findsNothing);
      expect(find.text('第 2 学期 · 1 门'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilterChip, '仅必修'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部学期'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('未指定学期').last);
      await tester.pumpAndSettle();
      expect(find.text('实践训练'), findsOneWidget);
      expect(find.textContaining('性质未标注'), findsOneWidget);
      expect(find.text('软件工程'), findsNothing);
      await tester.enterText(find.byType(TextField), 'D4');
      await tester.pumpAndSettle();
      expect(find.text('实践训练'), findsOneWidget);
    },
  );

  testWidgets(
    'personal plan filters nested requirements without summing parent targets',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(340, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final storage = MemoryEduStorage(await SharedPreferences.getInstance());
      await storage.setEduAccount(
        const EduAccount(username: 'fixture').encode(),
      );
      await storage.setEduDegreeAudit(
        'fixture',
        DegreeAudit(
          plans: [
            DegreePlan(
              id: 'A',
              name: '主修方案',
              goal: 10,
              earned: 6,
              groups: [
                DegreeGroup(
                  id: '1',
                  parentId: '-1',
                  name: '专业教育',
                  goal: 10,
                  earned: 6,
                  children: [
                    DegreeGroup(
                      id: '2',
                      parentId: '1',
                      name: '专业基础',
                      nature: '必修',
                      goal: 6,
                      earned: 6,
                      openCourses: 2,
                    ),
                    DegreeGroup(
                      id: '3',
                      parentId: '1',
                      name: '项目训练',
                      nature: '选修',
                      goal: 4,
                      selected: 2,
                      openCourses: 1,
                    ),
                  ],
                ),
              ],
            ),
            const DegreePlan(id: 'B', name: '另一方案', goal: 4, earned: 4),
          ],
          syncedAt: DateTime(2026, 9),
        ).encode(),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [storageProvider.overrideWithValue(storage)],
          child: const MaterialApp(home: PersonalPlanPage(planId: 'A')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('另一方案'), findsNothing);
      expect(find.textContaining('毕业要求 10 学分'), findsOneWidget);
      await tester.tap(find.text('学分未满'));
      await tester.tap(find.text('本学期有课'));
      await tester.enterText(find.byType(TextField), '专业教育');
      await tester.pumpAndSettle();
      expect(find.text('专业基础'), findsNothing);
      expect(find.text('项目训练'), findsOneWidget);
      expect(find.text('差 4 学分'), findsOneWidget);
      expect(find.textContaining('已选 2 学分'), findsOneWidget);
      await tester.tap(find.text('必修'));
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的课组'), findsOneWidget);
    },
  );
}
