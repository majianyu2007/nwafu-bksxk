import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/data/api_client.dart';
import 'package:nwafu_bksxk/data/auth_service.dart';
import 'package:nwafu_bksxk/data/course_service.dart';
import 'package:nwafu_bksxk/data/enroll_service.dart';
import 'package:nwafu_bksxk/data/info_service.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/ui/selected_page.dart';

ApiResult _reply({String code = '1', String msg = '', List rows = const []}) =>
    ApiResult(
      code: code,
      msg: msg,
      data: null,
      dataList: rows,
      totalCount: rows.length,
    );

class _Client extends ApiClient {
  _Client() : super(origin: 'http://localhost');

  List courses = const [];
  List public = const [
    {'teachingClassID': 'P1', 'courseName': '音乐鉴赏', 'chooseVolunteer': '1'},
    {'teachingClassID': 'P2', 'courseName': '美术鉴赏', 'chooseVolunteer': '2'},
  ];
  final exchanges = <Map<String, dynamic>?>[];
  final textbookWrites = <Map<String, dynamic>>[];
  final polls = <Map<String, dynamic>>[];
  var open = true;
  var queued = _reply();
  var status = Future.value(_reply());
  int publicReads = 0;

  @override
  Future<ApiResult> getJson(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
    bool addTimestamp = true,
    bool allowRelogin = true,
  }) async {
    switch (path) {
      case Api.courseResult:
      case Api.volunteerResult:
        return _reply(rows: courses);
      case Api.publicCourseResult:
        publicReads++;
        return _reply(rows: public);
      case '/sys/xsxkapp/elective/exchangeVolunteer.do':
        expect(auth && addTimestamp, isTrue);
        expect(allowRelogin, isFalse, reason: 'replaying a swap undoes it');
        exchanges.add(query);
        return queued;
      case Api.teachingTime:
      case Api.noArranged:
      case Api.unsuccessful:
      case Api.returnResults:
        return _reply();
      case Api.dictionary:
        return ApiResult.fromJson({
          'code': '1',
          'data': {
            'dictionaryList': {
              'TJCYY': [
                {'code': '03', 'name': '已有教材'},
              ],
            },
          },
        });
      default:
        throw StateError('Unexpected GET $path');
    }
  }

  @override
  Future<ApiResult> postForm(
    String path,
    Map<String, dynamic> form, {
    bool auth = true,
    Map<String, dynamic>? query,
    bool allowRelogin = true,
  }) async {
    switch (path) {
      case Api.batchIsOpen:
        expect(form, {'xklcdm': 'B'});
        return _reply(msg: open ? '1' : '0');
      case Api.studentStatus:
        polls.add(form);
        return status;
      case Api.textbookQuery:
        return _reply(
          rows: const [
            {'JCBH': 'A', 'SM': '已订教材', 'SFDG': '1'},
            {'JCBH': 'B', 'SM': '理论教材', 'SFDG': '0'},
            {'JCBH': 'C', 'SM': '实验教材', 'SFDG': '0'},
          ],
        );
      case Api.textbookModify:
        textbookWrites.add(form);
        return _reply();
      default:
        throw StateError('Unexpected POST $path');
    }
  }
}

class _Scope implements SessionScope {
  _Scope(_Client client)
    : auth = AuthService(client),
      course = CourseService(client),
      enroll = EnrollService(client),
      info = InfoService(client);
  @override
  final AuthService auth;
  @override
  final CourseService course;
  @override
  final EnrollService enroll;
  @override
  final InfoService info;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<ProviderContainer> _show(
  WidgetTester tester,
  _Client client, {
  bool volunteer = true,
}) async {
  final session = SessionState(
    phase: AuthPhase.loggedIn,
    student: StudentInfo(studentCode: 'S', name: '同学', campus: '01'),
    activeBatch: ElectiveBatch.fromJson({
      'code': 'B',
      'name': '当前轮次',
      'canSelect': '1',
      'canSelectBook': '1',
      'canDeleteBook': '1',
      'typeCode': volunteer ? '01' : '02',
    }),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        activeAccountIdProvider.overrideWith((ref) => 'acct'),
        sessionProvider.overrideWithValue(session),
        currentScopeProvider.overrideWithValue(_Scope(client)),
      ],
      child: const MaterialApp(home: Scaffold(body: SelectedPage())),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(
    tester.element(find.byType(SelectedPage)),
    listen: false,
  );
}

void main() {
  test('exchange follows original course groups, skipping linked labs', () async {
    final client = _Client()
      ..courses = const [
        {
          'courseNumber': 'K1',
          'courseName': '物理',
          'tcList': [
            {
              'teachingClassID': 'A',
              'chooseVolunteer': '1',
              'testTeachingClassID': 'L',
            },
            {'teachingClassID': 'L', 'isTest': '1', 'teachingPlace': '实验楼'},
            {'teachingClassID': 'B', 'chooseVolunteer': '2'},
          ],
        },
        {
          'courseNumber': 'K1',
          'tcList': [
            {'teachingClassID': 'C', 'chooseVolunteer': '3'},
          ],
        },
      ];
    final list = await CourseService(
      client,
    ).fetchSelected(studentCode: 'S', batchCode: 'B', volunteerRound: true);
    expect(list.map((tc) => tc.teachingClassId), ['A', 'B', 'C', 'P1', 'P2']);
    expect(list.first.linkedExperiment?.teachingPlace, '实验楼');
    expect(VolunteerExchange.adjacent(list, 0, up: true), isNull);
    expect(VolunteerExchange.adjacent(list, 1, up: false), isNull);
    expect(VolunteerExchange.adjacent(list, 2, up: false), isNull);
    expect(VolunteerExchange.adjacent(list, 4, up: false), isNull);
    client.status = Future.value(_reply(code: '-1', msg: '该志愿不可调整'));
    final outcome = await EnrollService(client).exchangeVolunteer(
      exchange: VolunteerExchange.adjacent(list, 1, up: true)!,
      studentCode: 'S',
      batchCode: 'B',
    );
    expect(client.exchanges.single, {
      'updateParam':
          '{"operationType":"3","studentCode":"S","electiveBatchCode":"B",'
          '"teachingClassID":"B","comment":"A","teachingClassType":"FANKC","isMajor":"1"}',
    });
    expect(client.polls.single, {'studentCode': 'S'});
    expect(outcome.success, isFalse);
    expect(outcome.pending, isFalse);
    expect(outcome.message, '该志愿不可调整');
  });

  test(
    'a rejected submission never polls an unrelated previous status',
    () async {
      final client = _Client()..queued = _reply(code: '0', msg: '轮次已结束');
      final list = await CourseService(
        client,
      ).fetchSelected(studentCode: 'S', batchCode: 'B', volunteerRound: true);
      final outcome = await EnrollService(client).exchangeVolunteer(
        exchange: VolunteerExchange.adjacent(list, 0, up: false)!,
        studentCode: 'S',
        batchCode: 'B',
      );
      expect(outcome.success, isFalse);
      expect(outcome.message, '轮次已结束');
      expect(client.polls, isEmpty);
    },
  );

  testWidgets('public swap requires confirmation, locks both rows and reloads', (
    tester,
  ) async {
    final decision = Completer<ApiResult>();
    final client = _Client()..status = decision.future;
    final container = await _show(tester, client);
    expect(find.text('上移'), findsOneWidget);
    expect(find.text('下移'), findsOneWidget);
    await tester.tap(find.text('下移'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第1志愿 → 第2志愿'), findsOneWidget);
    expect(find.textContaining('第2志愿 → 第1志愿'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(client.exchanges, isEmpty);
    await tester.tap(find.text('下移'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认交换'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(client.exchanges.single, {
      'updateParam':
          '{"operationType":"3","studentCode":"S","electiveBatchCode":"B",'
          '"teachingClassID":"P1","comment":"P2","teachingClassType":"XGXK","isMajor":"1"}',
    });
    final up = find.ancestor(
      of: find.text('上移'),
      matching: find.byWidgetPredicate((w) => w is FilledButton),
    );
    expect(tester.widget<FilledButton>(up).onPressed, isNull);
    expect(container.read(currentSelectionRevisionProvider), 0);
    client.public = const [
      {'teachingClassID': 'P2', 'courseName': '美术鉴赏', 'chooseVolunteer': '1'},
      {'teachingClassID': 'P1', 'courseName': '音乐鉴赏', 'chooseVolunteer': '2'},
    ];
    decision.complete(_reply(msg: '志愿交换成功'));
    await tester.pumpAndSettle();
    expect(find.text('志愿交换成功'), findsOneWidget);
    expect(client.publicReads, 2);
    expect(container.read(currentSelectionRevisionProvider), 1);
    expect(
      tester.getTopLeft(find.text('美术鉴赏')).dy,
      lessThan(tester.getTopLeft(find.text('音乐鉴赏')).dy),
    );
  });

  testWidgets('unsettled status stays pending without repeating the swap', (
    tester,
  ) async {
    final client = _Client()..status = Future.value(_reply(code: '0'));
    final container = await _show(tester, client);
    await tester.tap(find.text('下移'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认交换'));
    await tester.pumpAndSettle();
    expect(find.textContaining('服务器还在处理'), findsOneWidget);
    expect(client.exchanges, hasLength(1));
    expect(container.read(currentSelectionRevisionProvider), 1);
  });

  testWidgets('closed round and a superseded list cannot submit a swap', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _Client()..open = false;
    final container = await _show(tester, client);
    await tester.tap(find.text('下移'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认交换'));
    await tester.pumpAndSettle();
    expect(find.textContaining('轮次未开放'), findsOneWidget);
    expect(client.exchanges, isEmpty);
    client.open = true;
    await tester.tap(find.text('下移'));
    await tester.pumpAndSettle();
    container.invalidate(selectedCoursesProvider);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认交换'));
    await tester.pumpAndSettle();
    expect(client.exchanges, isEmpty);
  });

  testWidgets('bibliography never writes orders and retires a stale list', (
    tester,
  ) async {
    final client = _Client()
      ..courses = const [
        {'teachingClassID': 'T', 'courseName': '物理', 'hasBook': '1'},
      ];
    final container = await _show(tester, client, volunteer: false);
    await tester.tap(find.text('教材清单'));
    await tester.pumpAndSettle();
    expect(find.text('已订教材'), findsOneWidget);
    await tester.tap(find.text('未订购'));
    await tester.pumpAndSettle();
    expect(find.text('已订教材'), findsNothing);
    expect(find.text('理论教材'), findsOneWidget);
    container.invalidate(selectedCoursesProvider);
    await tester.pumpAndSettle();
    expect(find.text('理论教材'), findsNothing);
    expect(find.textContaining('重新打开教材清单'), findsOneWidget);
    expect(client.textbookWrites, isEmpty);
  });

  testWidgets(
    'normal selected classes show linked labs and preserve prior orders',
    (tester) async {
      final client = _Client()
        ..courses = const [
          {
            'teachingClassID': 'T',
            'courseName': '物理',
            'hasBook': '1',
            'testTeachingClassID': 'L',
          },
          {'teachingClassID': 'L', 'isTest': '1', 'teachingPlace': '实验楼'},
        ];
      await _show(tester, client, volunteer: false);
      expect(find.textContaining('实验楼'), findsOneWidget);
      expect(find.text('退选'), findsOneWidget);
      expect(find.text('上移'), findsNothing);
      await tester.tap(find.text('订购教材'));
      await tester.pumpAndSettle();
      expect(find.text('已订教材'), findsNothing);
      await tester.tap(find.text('实验教材'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(client.textbookWrites, isEmpty);
      expect(find.textContaining('《理论教材》'), findsOneWidget);
      expect(find.textContaining('不订购《实验教材》：已有教材'), findsOneWidget);
      await tester.tap(find.text('确认订购教材'));
      await tester.pumpAndSettle();
      expect(client.textbookWrites.single, {
        'xh': 'S',
        'jxbid': 'T',
        'xklcdm': 'B',
        'jcxx': 'A,B,C-03',
        'czlx': '1',
      });
      await tester.tap(find.text('退订教材'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已订教材'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(find.textContaining('退订《已订教材》：已有教材'), findsOneWidget);
      expect(client.textbookWrites, hasLength(1));
      await tester.tap(find.text('确认退订教材'));
      await tester.pumpAndSettle();
      expect(client.textbookWrites.last, {
        'xh': 'S',
        'jxbid': 'T',
        'xklcdm': 'B',
        'jcxx': 'A-03',
        'czlx': '0',
      });
    },
  );
}
