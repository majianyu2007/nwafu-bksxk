import 'dart:async';
import 'dart:convert';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/degree_providers.dart';
import 'package:nwafu_bksxk/app/edu_providers.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/cas_client.dart';
import 'package:nwafu_bksxk/data/ehall_service.dart';
import 'package:nwafu_bksxk/data/plan_courses.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/bridge_fixture.dart';
import 'support/edu_fixtures.dart';

const courseRow = {
  'PYFADM': 'P',
  'WID': 'row1',
  'KCH': 'A01',
  'KCM': '数学',
  'KZH': 'group',
  'KCXZDM_DISPLAY': '必修',
  'XF': '2.5',
  'XDXQ': '3,1,3',
  'XM': 'private',
};

void main() {
  const base = '/jwapp/sys/xsfacx';
  const path = '/jwapp/sys/jwpubapp/modules/pyfa/kzkccx.do';
  late EhallService service;
  late EduProtocol protocol;
  setUp(() {
    installBridgeFixture();
    protocol = EduProtocol()
      ..reply(
        'GET',
        '$base/*default/index.do',
        '<html></html>',
        headers: const {
          'x-bksxk-final-url': [
            'https://ehall.nwafu.edu.cn$base/*default/index.do',
          ],
        },
      )
      ..reply(
        'GET',
        '/jwapp/sys/funauthapp/api/getAppConfig/xsfacx-4766859113956613.do',
        {'APP_ID': '4766859113956613', 'MODULES': []},
      )
      ..reply('POST', '$base/modules/pyfacxepg/grpyfacx.do', {
        'code': '0',
        'datas': {
          'grpyfacx': {
            'rows': [
              {'XH': 'user', 'PYFADM': 'P'},
            ],
          },
        },
      });
    final client = CasClient(cookieJar: CookieJar());
    client.dio.httpClientAdapter = protocol;
    addTearDown(() => client.close(force: true));
    service = EhallService(client);
  });
  test(
    'a failed refresh preserves the last complete account snapshot',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = MemoryEduStorage(await SharedPreferences.getInstance());
      await storage.setEduAccount(const EduAccount(username: 'user').encode());
      final saved = PlanCourses([
        PlanCourse.fromRow(courseRow),
      ], DateTime.utc(2026)).encode();
      await storage.setEduPlanCourses('user', 'P', saved);
      final client = EduClient(storage);
      addTearDown(client.close);
      const appPath = kIsWeb ? 'studentWdksapApp' : 'xsfacx';
      const index = '/jwapp/sys/$appPath/*default/index.do';
      final offline = EduProtocol()
        ..reply(
          'GET',
          index,
          '',
          status: 429,
          headers: const {
            'x-bksxk-final-url': ['https://ehall.nwafu.edu.cn$index'],
          },
        );
      client.cas.dio.httpClientAdapter = offline;
      final container = ProviderContainer(
        overrides: [
          storageProvider.overrideWithValue(storage),
          eduClientProvider.overrideWithValue(client),
        ],
      );
      addTearDown(container.dispose);
      final complete = Completer<PlanCourseState>();
      final states = <PlanCourseState>[];
      container.listen(planCoursesProvider('P'), (_, next) {
        next.whenData((value) {
          states.add(value);
          if (!value.loading) complete.complete(value);
        });
        if (next.hasError) complete.completeError(next.error!);
      }, fireImmediately: true);
      final last = await complete.future;
      expect(states.first.loading, isTrue);
      expect(states.first.data!.courses.single.code, 'A01');
      expect(last.error?.kind, AppErrorKind.maintenanceOrThrottle);
      expect(last.data!.courses.single.semesters, [1, 3]);
      expect(storage.eduPlanCourses('user', 'P'), saved);
    },
  );

  void page(List<Map<String, Object?>> rows, {int count = 2}) =>
      protocol.reply('POST', path, {
        'code': '0',
        'datas': {
          'kzkccx': {'rows': rows, 'totalSize': '$count'},
        },
      });
  test(
    'reads every page from shared EMAP only for this personal plan',
    () async {
      page([courseRow]);
      page([
        {...courseRow, 'WID': 'row2', 'KCH': 'B', 'XDXQ': null, 'XF': 0},
      ]);
      final data = await service.planCourses('user', 'P');
      final forms = protocol.requests
          .skip(3)
          .map((r) => r.data as Map<String, dynamic>);
      expect(forms.map((f) => f['PYFADM']), ['P', 'P']);
      expect(forms.map((f) => f['pageNumber']), ['1', '2']);
      expect(data.courses.first.semesters, [1, 3]);
      expect(data.courses.first.credit, 2.5);
      expect(data.courses.last.semesters, isEmpty);
      expect(data.courses.last.credit, 0);
      expect(data.encode(), isNot(contains('private')));
      expect(PlanCourses.decode(data.encode())!.courses.first.semesters, [
        1,
        3,
      ]);
    },
  );
  for (final (name, rows) in <(String, List<Map<String, Object?>>)>[
    (
      'unfiltered plans',
      [
        {...courseRow, 'PYFADM': 'other'},
      ],
    ),
    ('repeated page', [courseRow]),
    ('missing page', []),
    (
      'malformed semester',
      [
        {...courseRow, 'WID': 'row2', 'XDXQ': '1,?'},
      ],
    ),
  ]) {
    test('rejects $name rather than publishing incomplete results', () async {
      page([courseRow]);
      page(rows);
      await expectLater(
        service.planCourses('user', 'P'),
        throwsA(
          isA<AppError>().having(
            (e) => e.kind,
            'kind',
            AppErrorKind.schemaOrRedirect,
          ),
        ),
      );
      expect(protocol.steps, isEmpty);
    });
  }
  test(
    'another identity cannot query this plan even with a matching plan id',
    () async {
      await expectLater(
        service.planCourses('other', 'P'),
        throwsA(
          isA<AppError>().having((e) => e.kind, 'kind', AppErrorKind.account),
        ),
      );
      expect(protocol.requests.last.uri.path, endsWith('/grpyfacx.do'));
    },
  );
  test(
    'cache belongs to an identity and plan and follows logout cleanup',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = MemoryEduStorage(await SharedPreferences.getInstance());
      final data = PlanCourses([
        PlanCourse.fromRow(courseRow),
      ], DateTime.utc(2026)).encode();
      await storage.setEduPlanCourses('a', 'p', data);
      expect(storage.eduPlanCourses('b', 'p'), isNull);
      expect(storage.eduPlanCourses('a', 'q'), isNull);
      await storage.setEduPlanCourses('b', 'p', data);
      await storage.clearEduData('a');
      expect(storage.eduPlanCourses('a', 'p'), isNull);
      expect(storage.eduPlanCourses('b', 'p'), data);
      expect(PlanCourses.decode(jsonEncode({'courses': []})), isNull);
    },
  );
}
