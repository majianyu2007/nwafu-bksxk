import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/data/api_client.dart';
import 'package:nwafu_bksxk/data/auth_service.dart';
import 'package:nwafu_bksxk/data/course_facets.dart';
import 'package:nwafu_bksxk/data/course_service.dart';
import 'package:nwafu_bksxk/data/enroll_service.dart';
import 'package:nwafu_bksxk/data/info_service.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/data/monitor_engine.dart';
import 'package:nwafu_bksxk/data/captcha.dart';
import 'package:nwafu_bksxk/ui/courses_controller.dart';
import 'package:nwafu_bksxk/ui/courses_page.dart';
import 'package:nwafu_bksxk/data/storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DeferredCourseService extends CourseService {
  _DeferredCourseService() : super(ApiClient(origin: 'http://localhost'));

  final requests = <String, Completer<List<CourseRow>>>{};
  int catalogRequests = 0;

  @override
  Future<({List<CourseRow> rows, int totalCount})> fetchCatalogPage({
    required String studentCode,
    required String campus,
    required String batchCode,
    String queryContent = '',
    int pageSize = 20,
    int pageNumber = 0,
  }) async {
    catalogRequests++;
    expect(queryContent, isEmpty);
    return (
      rows: CourseService.catalogRowsFromJson([
        for (final type in ['甲', '乙'])
          {'courseNumber': type, 'teachingClassID': type, 'xflb': type},
      ]),
      totalCount: 2,
    );
  }

  @override
  Future<List<CourseRow>> fetchCourses({
    required CourseKind kind,
    required String studentCode,
    required String campus,
    required String batchCode,
    String queryContent = '',
    int firstPageSize = 1000,
    int maxPages = 50,
  }) {
    return (requests[queryContent] = Completer<List<CourseRow>>()).future;
  }
}

class _SignedInSessionController extends SessionController {
  _SignedInSessionController(super.ref, super.id) {
    state = SessionState(
      phase: AuthPhase.loggedIn,
      student: StudentInfo(studentCode: 'S', name: 'Student', campus: '01'),
      batches: [batch],
      activeBatch: batch,
    );
  }

  void switchRound(String code) {
    state = state.copyWith(activeBatch: ElectiveBatch.fromJson({
      'code': code, 'typeCode': '01', 'canSelect': '1',
    }));
  }

  static final batch = ElectiveBatch(
    code: 'B',
    name: 'Batch',
    batchType: '1',
    canSelect: true,
  );
}

CourseRow _row(String name) => CourseRow(
      courseNumber: name,
      courseName: name,
      credit: '1',
      courseNatureName: '',
      departmentName: '',
      number: 0,
      selected: false,
      teachingClasses: const [],
      raw: {'courseName': name, 'courseNumber': name, 'credit': '1'},
    );

/// A scope whose course service is the deferred fake and whose engine and
/// manager never touch the network.
SessionScope _scope(String id, CourseService course, {ApiClient? api}) {
  final client = api ?? ApiClient(origin: 'http://localhost');
  final auth = AuthService(client);
  final enroll = EnrollService(client);
  return SessionScope(
    accountId: id,
    client: client,
    auth: auth,
    course: course,
    enroll: enroll,
    info: InfoService(client),
    manager: SessionManager(
        client: client,
        auth: auth,
        solver: OcrCaptchaSolver((_) async => null)),
    engine: MonitorEngine(courseService: course, enrollService: enroll),
  );
}

class _FilterClient extends ApiClient {
  _FilterClient() : super(origin: 'http://localhost');

  @override
  Future<ApiResult> getJson(String path, {Map<String, dynamic>? query,
      bool auth = true, bool addTimestamp = true, bool allowRelogin = true}) async {
    return ApiResult.fromJson({
      'code': '1',
      'msg': switch (path) {
        '/sys/xsxkapp/publicinfo/zx/nj.do' => '{"2026":"2026级","2025":"2025级"}',
        '/sys/xsxkapp/publicinfo/zx/yx.do' => '{"A":"农学院"}',
        '/sys/xsxkapp/publicinfo/zx/zy.do' =>
          '{"M":{"ZXNJ":"2026","ZXYX":"A","ZXZYMC":"农学"},'
          '"N":{"ZXNJ":"2025","ZXYX":"A","ZXZYMC":"植物科学"}}',
        Api.dictionary => '',
        _ => throw StateError(path),
      },
      if (path == Api.dictionary) 'data': {
        'dictionaryList': {
          'KCXZ': [{'code': '01', 'name': '必修'}],
          'KCLB': [{'code': '02', 'name': '专业课'}],
        },
      },
    });
  }
}

void main() {
  const id = 'acct';
  late _DeferredCourseService service;
  late ProviderContainer container;
  late CoursesController controller;
  CoursesState current() => container.read(coursesOfProvider(id));

  setUp(() async {
    service = _DeferredCourseService();
    SharedPreferences.setMockInitialValues({});
    final storage = Storage(await SharedPreferences.getInstance());
    final api = _FilterClient();
    container = ProviderContainer(
      overrides: [
        storageProvider.overrideWithValue(storage),
        sessionScopeProvider(id).overrideWithValue(_scope(id, service, api: api)),
        sessionControllerProvider(id)
            .overrideWith((ref) => _SignedInSessionController(ref, id)),
        activeAccountIdProvider.overrideWith((ref) => id),
        publicInfoServiceProvider.overrideWithValue(InfoService(api)),
        sysParamsProvider.overrideWith((ref) async => SysParams.empty),
      ],
    );
    addTearDown(container.dispose);
    controller = container.read(coursesOfProvider(id).notifier);
  });

  test('an advisor jump replaces query and filters even within one tab', () async {
    controller.setQuery('old');
    controller.setFilters(const CourseFilters(onlyOnline: true));
    controller.setKind(CourseKind.fankc, courseCode: 'C1');
    service.requests['C1']!.complete([_row('C1')]);
    await pumpEventQueue();
    expect(current().visibleRows.single.courseNumber, 'C1');
    expect(current().filters.isActive, isFalse);
    controller.setKind(CourseKind.tykc, courseCode: 'C2');
    service.requests['C2']!.complete([_row('C2')]);
    await pumpEventQueue();
    expect(current().kind, CourseKind.tykc);
    expect(current().query, 'C2');
  });

  test('a stale course response cannot overwrite the newest query', () async {
    controller.setQuery('first');
    final first = controller.load();
    controller.setQuery('second');
    final second = controller.load();

    service.requests['second']!.complete([_row('newest')]);
    await second;
    expect(
        container.read(coursesOfProvider(id)).rows.single.courseName, 'newest');

    service.requests['first']!.complete([_row('stale')]);
    await first;
    expect(
        container.read(coursesOfProvider(id)).rows.single.courseName, 'newest');
  });

  test('an unsuccessful new search never shows rows from the last query', () async {
    final first = controller.load();
    service.requests['']!.complete([_row('old')]);
    await first;
    controller.setQuery('new');
    final second = controller.load();
    expect(current().rows, isEmpty);
    service.requests['new']!.completeError(TimeoutException('slow'));
    await second;
    expect(current().error, contains('slow'));
    expect(current().rows, isEmpty);
    expect(current().cachedAt, isNull);
  });

  test('official filters use distinct caches and keep local changes offline', () async {
    final first = controller.load();
    service.requests['']!.complete([_row('base')]);
    await first;
    final filtered = const CourseFilters().select(
        CourseFacet.nature, const DictEntry(code: '01', name: '必修'));
    controller.setFilters(filtered);
    expect(current().rows, isEmpty);
    service.requests['KCXZ:01,']!.completeError(TimeoutException('offline'));
    await pumpEventQueue();
    expect(current().rows, isEmpty);
    expect(current().error, contains('offline'));
    controller.setFilters(filtered.copyWith(hideConflict: true));
    expect(current().loading, isFalse);
    controller.setFilters(const CourseFilters());
    expect(current().rows.single.courseName, 'base');
    service.requests['']!.complete([_row('fresh')]);
    await pumpEventQueue();
    expect(current().rows.single.courseName, 'fresh');
  });

  test('a background catalogue cannot keep previous live rows across rounds', () async {
    controller.setKind(CourseKind.qxkc);
    await pumpEventQueue();
    expect(current().catalogComplete, isTrue);
    controller.setFilters(const CourseFilters(creditType: '乙'));
    controller.setQuery('乙');
    expect(current().visibleRows.single.courseNumber, '乙');
    expect(service.catalogRequests, 1);

    controller.setKind(CourseKind.fankc);
    service.requests['乙']!.complete([_row('previous')]);
    await pumpEventQueue();
    expect(current().rows.single.courseName, 'previous');
    final session = container.read(sessionControllerProvider(id).notifier)
        as _SignedInSessionController;
    session.switchRound('B2');
    expect(current().rows, isEmpty);
    expect(current().volunteerRound, isTrue);
    service.requests['乙']!.completeError(TimeoutException('offline'));
    await pumpEventQueue();
    expect(current().rows, isEmpty);
    expect(current().error, contains('offline'));
  });

  testWidgets('narrow filter sheet links grade, college and major on empty results',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    controller.setKind(CourseKind.fawkc);
    service.requests['']!.complete([]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: CoursesPage())),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('筛选课程'));
    await tester.pumpAndSettle();

    Future<void> choose(String label, String option, String query) async {
      final menu = find.byTooltip(label);
      await tester.ensureVisible(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(option));
      await tester.pump();
      service.requests[query]!.complete([]);
      await tester.pumpAndSettle();
    }

    expect(find.byTooltip('专业'), findsNothing);
    await choose('年级', '2026级', 'ZXNJ:2026,');
    await choose('院系', '农学院', 'ZXYX:A,ZXNJ:2026,');
    await choose('专业', '农学', 'ZXZY:M,ZXYX:A,ZXNJ:2026,');
    await choose('课程类别', '专业课', 'ZXZY:M,ZXYX:A,ZXNJ:2026,KCLB:02,');
    await choose('年级', '2025级', 'ZXYX:A,ZXNJ:2025,KCLB:02,');
    expect(find.textContaining('专业 · 农学'), findsNothing);
    await choose('专业', '植物科学', 'ZXZY:N,ZXYX:A,ZXNJ:2025,KCLB:02,');
    await tester.tap(find.text('清除筛选'));
    await tester.pump();
    service.requests['']!.complete([]);
    await tester.pumpAndSettle();
    expect(current().filters.isActive, isFalse);
    expect(tester.takeException(), isNull);
  });
}
