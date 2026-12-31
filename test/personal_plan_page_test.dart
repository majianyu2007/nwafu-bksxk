import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/edu_providers.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/data/degree_audit.dart';
import 'package:nwafu_bksxk/ui/personal_plan_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/edu_fixtures.dart';

void main() {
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
