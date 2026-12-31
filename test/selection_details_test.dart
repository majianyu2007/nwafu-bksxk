import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/api_client.dart';
import 'package:nwafu_bksxk/data/course_service.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/data/selection_detail_service.dart';
import 'package:nwafu_bksxk/ui/selection_details.dart';
import 'package:nwafu_bksxk/ui/teaching_class_detail.dart';

class _Client extends ApiClient {
  _Client() : super(origin: 'http://localhost');
  final forms = <Map<String, dynamic>>[];
  final teacherQueries = <Map<String, dynamic>?>[];
  Completer<ApiResult>? pendingScores;

  @override
  Future<ApiResult> getJson(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
    bool addTimestamp = true,
    bool allowRelogin = true,
  }) async {
    if (path == Api.teachingClassDetail || path == Api.courseDetail) {
      return ApiResult.fromJson({'code': '1', 'data': {}});
    }
    expect(path, '/sys/xsxkapp/publicinfo/queryjzg.do');
    expect(auth, isFalse);
    expect(addTimestamp, isFalse);
    teacherQueries.add(query);
    return ApiResult.fromJson({
      'code': '1',
      'data': {
        'NAME': '张老师',
        'JOB_TITLE': '教授',
        'UNDERGRADUATE_TOTAL_TEACH_TIME': 0,
        'NO': 'staff-7',
        'SEX': '男',
        'COUNTRY': '中国',
        'PHONE': 'private',
        'COMPANY_NAME': {'address': 'private'},
        'wid': 'private',
      },
    });
  }

  @override
  Future<ApiResult> postForm(
    String path,
    Map<String, dynamic> form, {
    bool auth = true,
    Map<String, dynamic>? query,
    bool allowRelogin = true,
  }) async {
    expect(auth, isTrue);
    forms.add(form);
    if (path == '/sys/xsxkapp/elective/course/kcssfa.do') {
      return ApiResult.fromJson({
        'code': '1',
        'totalCount': '11',
        'dataList': [
          {
            'campusName': forms.length == 1 ? '2024' : '2025',
            'type': '计算机科学',
            'courseNatureName': '必修',
            'departmentName': '信息学院',
          },
        ],
      });
    }
    expect(path, '/sys/xsxkapp/student/xscj.do');
    if (pendingScores != null) return pendingScores!.future;
    return ApiResult.fromJson({
      'code': '1',
      'dataList': [
        {'schoolTermName': '秋', 'courseNumber': 'A', 'score': 0},
        {'schoolTermName': '秋', 'courseNumber': 'AB', 'score': 91},
        {
          'schoolTermName': '春',
          'courseNumber': 'A',
          'score': '良好',
          'retakeTypeName': '重修',
        },
      ],
    });
  }
}

class _Scope extends Fake implements SessionScope {
  _Scope(this.client);
  @override
  final ApiClient client;
  @override
  late final course = CourseService(client);
}

final _batch = StateProvider((ref) => 'B');

Future<void> _open(WidgetTester tester, _Client client) async {
  final tc = TeachingClass.fromJson({
    'courseNumber': 'A',
    'courseName': '算法',
    'teachingClassID': 'class-1',
    'teacherName': '张老师',
    'teacherNameList': '张老师(教授)|staff-7|,张老师(教授)|staff-7|',
  });
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        currentScopeProvider.overrideWithValue(_Scope(client)),
        sessionProvider.overrideWith(
          (ref) => SessionState(
            phase: AuthPhase.loggedIn,
            student: StudentInfo(studentCode: 'S', name: '同学', campus: '01'),
            activeBatch: ElectiveBatch.fromJson({'code': ref.watch(_batch)}),
          ),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTeachingClassDetail(context, tc),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  expect(client.forms, isEmpty);
  expect(client.teacherQueries, isEmpty);
}

void main() {
  test(
    'teacher lookup uses the tuple code and projects only public fields',
    () async {
      final client = _Client();
      final service = SelectionDetailService(
        client,
        studentCode: 'S',
        batchCode: 'B',
      );
      final teachers = CourseTeacher.fromClass(
        TeachingClass.fromJson({
          'teacherName':
              '张老师|staff-7|https://invalid.test,张老师|staff-7|,李老师||,王老师',
        }),
      );
      expect(teachers.single.label, '张老师');
      expect(await service.teacher(teachers.single), {
        '姓名': '张老师',
        '职称': '教授',
        '本科授课学时': '0',
      });
      expect(client.teacherQueries.single, {'jsh': 'staff-7'});
    },
  );

  testWidgets('teacher details stay private and only load on request', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _Client();
    await _open(tester, client);
    await tester.tap(find.text('教师详情'));
    await tester.pumpAndSettle();
    expect(client.teacherQueries.single, {'jsh': 'staff-7'});
    expect(find.text('本科授课学时'), findsOneWidget);
    expect(find.textContaining('staff-7', findRichText: true), findsNothing);
    expect(find.textContaining('private', findRichText: true), findsNothing);
  });

  test('closed grade menu is not an empty transcript', () async {
    final client = _Client()..pendingScores = Completer<ApiResult>();
    client.pendingScores!.complete(
      ApiResult.fromJson({'code': '0', 'msg': '不能查看成绩:成绩菜单未开放'}),
    );
    final service = SelectionDetailService(
      client,
      studentCode: 'S',
      batchCode: 'B',
    );
    await expectLater(
      service.scores(),
      throwsA(
        isA<AppError>().having(
          (error) => error.message,
          'message',
          contains('成绩菜单未开放'),
        ),
      ),
    );
  });

  testWidgets(
    'plans request just the selected page for the active student and batch',
    (tester) async {
      final client = _Client();
      await _open(tester, client);
      await tester.tap(find.text('课程所属方案'));
      await tester.pumpAndSettle();
      expect(find.text('2024级 · 计算机科学 · 必修'), findsOneWidget);
      await tester.tap(find.byTooltip('下一页'));
      await tester.pumpAndSettle();
      expect(find.text('2025级 · 计算机科学 · 必修'), findsOneWidget);
      expect(client.forms, [
        for (final page in ['0', '1'])
          {
            'querySetting':
                '{"data":{"studentCode":"S","electiveBatchCode":"B",'
                '"courseNumber":"A"},"pageSize":"10","pageNumber":"$page"}',
          },
      ]);
    },
  );

  testWidgets(
    'grade filter uses exact course number across terms without refetching',
    (tester) async {
      final client = _Client();
      await _open(tester, client);
      await tester.tap(find.text('成绩详情'));
      await tester.pumpAndSettle();
      expect(find.text('成绩：0'), findsOneWidget);
      expect(find.text('重修 · 成绩：良好'), findsOneWidget);
      expect(find.text('成绩：91'), findsNothing);
      await tester.tap(find.text('仅本课 · A'));
      await tester.pumpAndSettle();
      expect(find.text('成绩：91'), findsOneWidget);
      expect(client.forms.single, {
        'electiveBatchCode': 'B',
        'studentCode': 'S',
      });
    },
  );

  testWidgets('late grades stay hidden after the user changes batches', (
    tester,
  ) async {
    final client = _Client()..pendingScores = Completer<ApiResult>();
    await _open(tester, client);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
    await tester.tap(find.text('成绩详情'));
    await tester.pump();
    expect(client.forms.single['electiveBatchCode'], 'B');
    container.read(_batch.notifier).state = 'C';
    client.pendingScores!.complete(
      ApiResult.fromJson({
        'code': '1',
        'dataList': [
          {'courseNumber': 'A', 'score': 88},
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SelectionScopeChanged), findsWidgets);
    expect(find.text('成绩：88'), findsNothing);
    expect(client.forms, hasLength(1));
  });
}
