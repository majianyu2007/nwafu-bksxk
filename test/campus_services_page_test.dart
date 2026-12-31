import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/edu_providers.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/ui/campus_services_page.dart';
import 'package:nwafu_bksxk/ui/timetable_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/edu_fixtures.dart';
import 'support/bridge_fixture.dart';

const _path = '/jsonp/ywtb/searchAppAndService';

Map<String, dynamic> _result(String name) => {
  'hasLogin': true,
  'result': 'success',
  'data': {
    'appList': [
      {'appId': '42', 'appName': name, 'hasPermission': true},
    ],
  },
};

Future<EduProtocol> _show(WidgetTester tester, {bool signedIn = true}) async {
  SharedPreferences.setMockInitialValues({});
  final storage = MemoryEduStorage(await SharedPreferences.getInstance());
  if (signedIn) {
    await storage.setEduAccount(const EduAccount(username: 'fixture').encode());
  }
  final protocol = EduProtocol();
  final client = EduClient(storage)..cas.dio.httpClientAdapter = protocol;
  addTearDown(client.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storageProvider.overrideWithValue(storage),
        eduClientProvider.overrideWithValue(client),
      ],
      child: const MaterialApp(home: CampusServicesPage()),
    ),
  );
  return protocol;
}

void main() {
  setUp(installBridgeFixture);
  testWidgets('signed-out students can filter and enter the native timetable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final protocol = await _show(tester, signedIn: false);
    expect(find.text('登录统一身份认证'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '课表');
    await tester.pump();
    expect(find.text('图书馆'), findsNothing);
    await tester.tap(find.text('我的课表'));
    await tester.pumpAndSettle();
    expect(find.byType(TimetablePage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('课表'), findsOneWidget);
    expect(protocol.requests, isEmpty);
  });

  testWidgets(
    'only submitted queries leave the device; stale replies are discarded',
    (tester) async {
      Future<void> settleResponse() async {
        // Browser stream decoding needs one event turn outside fake time.
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
      }

      final pending = Completer<ResponseBody>();
      final protocol = await _show(tester);
      protocol
        ..add('GET', _path, (_) => pending.future)
        ..reply('GET', _path, _result('校园卡服务'));
      await tester.enterText(find.byType(TextField), '方案');
      await tester.pump();
      expect(find.text('学业进度'), findsOneWidget);
      expect(protocol.requests, isEmpty);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.enterText(find.byType(TextField), '校园卡');
      await tester.pump();
      await tester.tap(find.byTooltip('搜索一网通办'));
      await settleResponse();
      expect(find.text('校园卡服务'), findsOneWidget);
      pending.complete(EduProtocol.response(_result('旧培养方案')));
      await settleResponse();
      expect(find.text('旧培养方案'), findsNothing);
      expect(find.text('校园卡服务'), findsOneWidget);
      await tester.tap(find.byTooltip('清空'));
      await tester.pumpAndSettle();
      expect(find.text('校园卡服务'), findsNothing);
      expect(find.text('图书馆'), findsOneWidget);
    },
  );
}
