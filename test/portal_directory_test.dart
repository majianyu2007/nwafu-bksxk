import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/cas_client.dart';
import 'package:nwafu_bksxk/data/portal_service.dart';

import 'support/edu_fixtures.dart';
import 'support/bridge_fixture.dart';

const _path = '/jsonp/ywtb/searchAppAndService';
const _app = {
  'appId': '4766859113956613',
  'appName': '培养方案查询',
  'description': '<p>院系&nbsp;与专业</p>',
  'hasPermission': true,
  'maintaining': false,
  'opening': true,
  'url': 'https://outside.example/redirect',
};

Map<String, dynamic> _results(List<Object> apps) => {
  'hasLogin': true,
  'result': 'success',
  'data': {'appList': apps, 'questionList': [], 'serviceList': []},
};

void main() {
  late EduProtocol protocol;
  late PortalService portal;

  setUp(() {
    installBridgeFixture();
    protocol = EduProtocol();
    final dio = Dio(
      BaseOptions(
        responseType: ResponseType.plain,
        followRedirects: false,
        validateStatus: (status) => status != null && status < 500,
      ),
    )..httpClientAdapter = protocol;
    addTearDown(dio.close);
    portal = PortalService(CasClient(cookieJar: CookieJar(), dio: dio));
  });

  test('existing portal session works without visiting /login', () async {
    protocol.reply('GET', _path, _results([_app]));
    final apps = await portal.searchApps('  方案 & a+b?#  ');
    final request = protocol.requests.single;
    expect(request.uri.origin, kNewEhallOrigin);
    expect(request.uri.queryParameters['searchKey'], '方案 & a+b?#');
    expect(request.uri.queryParameters['pageNumber'], '1');
    expect(request.uri.queryParameters['pageSize'], '25');
    expect(apps.single.name, '培养方案查询');
    expect(apps.single.description, '院系 与专业');
    expect(
      apps.single.url.toString(),
      'https://newehall.nwafu.edu.cn/appShow?appId=4766859113956613',
    );
  });

  test(
    'anonymous success is not a signed-in search; obtain CAS ticket',
    () async {
      protocol
        ..reply('GET', _path, {
          ..._results([_app]),
          'hasLogin': false,
        })
        ..reply('GET', '/login', '<html>portal</html>', headers: const {
          'x-bksxk-final-url': ['$kNewEhallOrigin/login'],
        })
        ..reply('GET', _path, _results([]));
      expect(await portal.searchApps('方案'), isEmpty);
      expect(protocol.steps, isEmpty);
      expect(protocol.requests.last.uri.queryParameters['searchKey'], '方案');
    },
  );

  test('rejects untrusted IDs and never links unavailable apps', () async {
    for (final id in ['', '12&url=https://outside.example', '1/2', '2#x']) {
      expect(portalAppLink(id), isNull);
    }
    protocol.reply(
      'GET',
      _path,
      _results([
        {..._app, 'appId': '123&next=outside'},
        {..._app, 'hasPermission': false},
        {..._app, 'appId': '42', 'maintaining': true},
        {..._app, 'appId': '43', 'opening': false},
      ]),
    );
    final apps = await portal.searchApps('查询');
    expect(apps.map((app) => app.unavailable), ['当前账号暂无权限', '维护中', '暂未开放']);
    expect(apps.map((app) => app.url), everyElement(isNull));
  });

  test(
    'blank searches stay local; malformed data is not an empty result',
    () async {
      expect(await portal.searchApps('  '), isEmpty);
      expect(protocol.requests, isEmpty);
      protocol.reply('GET', _path, {
        'hasLogin': true,
        'result': 'success',
        'data': {'appList': 'not a list'},
      });
      await expectLater(
        portal.searchApps('证书'),
        throwsA(
          isA<AppError>().having(
            (error) => error.kind,
            'kind',
            AppErrorKind.schemaOrRedirect,
          ),
        ),
      );
    },
  );
}
