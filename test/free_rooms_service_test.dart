import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/cas_client.dart';
import 'package:nwafu_bksxk/data/ehall_service.dart';

import 'support/edu_fixtures.dart';
import 'support/bridge_fixture.dart';

const _redirect = {
  'x-bksxk-final-url': ['https://ehall.nwafu.edu.cn/jwapp/sys/kxjas/*default/index.do'],
};

void main() {
  final date = DateTime.utc(2026, 9, 7);
  const path = '/jwapp/sys/kxjas/modules/kxjscx/cxkxjs.do';
  late EduProtocol protocol;
  late EhallService service;

  setUp(() {
    installBridgeFixture();
    protocol = EduProtocol()
      ..reply('GET', '/jwapp/sys/kxjas/*default/index.do', '<html></html>',
          headers: _redirect)
      ..reply(
        'GET',
        '/jwapp/sys/funauthapp/api/getAppConfig/kxjas-4768402106681759.do',
        {'APP_ID': '4768402106681759', 'MODULES': []},
      );
    final cas = CasClient(cookieJar: CookieJar());
    cas.dio.httpClientAdapter = protocol;
    addTearDown(() => cas.close(force: true));
    service = EhallService(cas);
  });

  void page(List<String> names, {Object? total}) {
    protocol.reply('POST', path, {
      'code': '0',
      'datas': {
        'cxkxjs': {
          'totalSize': ?total,
          'rows': [
            for (final name in names) {'JASMC': name},
          ],
        },
      },
    });
  }

  test(
    'continues through a server-capped page without losing the range',
    () async {
      page(['N8101', 'N8102'], total: '3');
      page(['S1203'], total: 3);
      final rooms = await service.freeRooms(date, 2, 9);
      expect(rooms.map((r) => r.name), ['N8101', 'N8102', 'S1203']);
      final forms = protocol.requests.skip(2).map((r) => r.data as Map);
      expect(forms.map((f) => f['pageNumber']), ['1', '2']);
      for (final f in forms) {
        expect(f['KXRQ'], '2026-09-07');
        expect(f['KSJC'], '2');
        expect(f['JSJC'], '9');
      }
    },
  );

  test('an unpaged response and a genuinely empty slot are complete', () async {
    page(['N8101']);
    page([], total: '0');
    expect((await service.freeRooms(date, 11, 11)).single.name, 'N8101');
    final form = protocol.requests.last.data as Map;
    expect(form['KSJC'], '11');
    expect(form['JSJC'], '11');
    expect(await service.freeRooms(date, 1, 1), isEmpty);
  });

  for (final incomplete in [
    <String>[],
    ['N8101'],
  ]) {
    test(
      'a stalled page $incomplete never publishes a partial free list',
      () async {
        page(['N8101'], total: 2);
        page(incomplete, total: 2);
        await expectLater(
          service.freeRooms(date, 1, 2),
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
  }

  test('rate limiting is not a login failure or an empty list', () async {
    protocol.reply('POST', path, 'Too Many Requests', status: 429);
    await expectLater(
      service.freeRooms(date, 1, 2),
      throwsA(
        isA<AppError>().having(
          (e) => e.kind,
          'kind',
          AppErrorKind.maintenanceOrThrottle,
        ),
      ),
    );
  });

  test('an activation throttle does not trigger credential recovery', () async {
    protocol.steps.clear();
    protocol.reply(
      'GET',
      '/jwapp/sys/kxjas/*default/index.do',
      '',
      headers: _redirect,
      status: 429,
    );
    await expectLater(
      service.freeRooms(date, 3, 3),
      throwsA(
        isA<AppError>().having(
          (e) => e.kind,
          'kind',
          AppErrorKind.maintenanceOrThrottle,
        ),
      ),
    );
    expect(protocol.requests, hasLength(1));
  });

  test('invalid ranges never leave the client', () async {
    for (final (from, to) in [(0, 1), (3, 2), (1, 12)]) {
      await expectLater(service.freeRooms(date, from, to), throwsRangeError);
    }
    expect(protocol.requests, isEmpty);
  });
}
