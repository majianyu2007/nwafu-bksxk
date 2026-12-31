import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/edu_providers.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/app/room_providers.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/edu_models.dart';
import 'package:nwafu_bksxk/ui/free_rooms_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/edu_fixtures.dart';

const _north = FreeRoom(
  name: 'N8101',
  building: '北八教学楼',
  campus: '北校区',
  seats: 60,
  freeTimes: '',
);

Future<void> _open(
  WidgetTester tester,
  Future<List<FreeRoom>> Function(DateTime, int, int) fetch,
) async {
  SharedPreferences.setMockInitialValues({});
  final store = MemoryEduStorage(await SharedPreferences.getInstance());
  await store.setEduAccount(const EduAccount(username: 'fixture').encode());
  final container = ProviderContainer(
    overrides: [
      storageProvider.overrideWithValue(store),
      roomQueriesProvider.overrideWithValue(RoomQueries(fetch)),
      // 14:10 CST on the first day of the winter schedule, during period 5.
      clockProvider.overrideWith(
        (_) => Stream.value(DateTime.utc(2026, 10, 1, 6, 10)),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(clockProvider.future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: FreeRoomsPage()),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('loads five blocks serially and retries only a throttled block', (
    tester,
  ) async {
    final calls = <(int, int)>[];
    final gate = Completer<List<FreeRoom>>();
    await _open(tester, (date, from, to) async {
      calls.add((from, to));
      if (calls.length == 1) return gate.future;
      if (calls.length == 2) {
        throw AppError(AppErrorKind.maintenanceOrThrottle, message: '访问频繁');
      }
      return [_north];
    });
    expect(calls, [(5, 6)]);
    gate.complete([_north]);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(calls, [(5, 6), (1, 2)]);
    expect(find.textContaining('已查 1/5'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(calls, [(5, 6), (1, 2), (1, 2), (3, 4), (7, 8), (9, 11)]);
    expect(find.textContaining('已查 5/5'), findsOneWidget);
    expect(find.text('N8101'), findsOneWidget);
  });

  testWidgets('failed slot stays unknown, retry preserves successful slots', (
    tester,
  ) async {
    final calls = <int>[];
    var broken = true;
    await _open(tester, (_, from, to) async {
      calls.add(from);
      if (from == 3 && broken) {
        throw AppError(AppErrorKind.schemaOrRedirect, message: '分页不完整');
      }
      return [_north];
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('3-4 节 未查到'), findsOneWidget);
    expect(find.text('N8101'), findsOneWidget);
    await tester.tap(find.text('3-4'));
    await tester.pumpAndSettle();
    expect(find.text('没有符合条件的空教室'), findsNothing);
    expect(find.text('N8101'), findsNothing);
    broken = false;
    await tester.tap(find.text('重试未查到的时段'));
    await tester.pumpAndSettle();
    expect(calls, [5, 1, 3, 7, 9, 3]);
    expect(find.text('N8101'), findsOneWidget);
    expect(find.textContaining('可用至 21:25'), findsOneWidget);
  });

  testWidgets('a persistent timeout does not block the other intervals', (
    tester,
  ) async {
    final calls = <int>[];
    await _open(tester, (_, from, to) async {
      calls.add(from);
      if (from == 5) throw AppError(AppErrorKind.timeout, message: '连接超时');
      return [_north];
    });
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(calls, [5, 5, 1, 3, 7, 9]);
    expect(find.textContaining('已查 4/5'), findsOneWidget);
    await tester.tap(find.text('N8101'));
    await tester.pumpAndSettle();
    expect(find.text('没查到'), findsOneWidget);
    expect(find.text('空闲'), findsNWidgets(4));
    expect(find.text('非全程空闲'), findsNothing);
  });

  testWidgets('stops after the first authentication failure', (tester) async {
    var calls = 0;
    await _open(tester, (_, from, to) async {
      calls++;
      throw AppError(AppErrorKind.sessionExpired, message: '认证失效');
    });
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('重新登录'), findsOneWidget);
    expect(find.text('正在查询空教室…'), findsNothing);
    expect(find.text('没有符合条件的空教室'), findsNothing);
  });

  testWidgets(
    'phone: exact period and cross-block range use separate queries',
    (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <(int, int)>[];
      await _open(tester, (_, from, to) async {
        calls.add((from, to));
        return from == to || (from == 2 && to == 9) ? [_north] : [];
      });
      await tester.pumpAndSettle();
      expect(find.text('没有符合条件的空教室'), findsOneWidget);
      await tester.tap(find.text('当前 · 第 5 节'));
      await tester.pumpAndSettle();
      expect(calls.last, (5, 5));
      expect(find.textContaining('14:00–14:45'), findsOneWidget);
      expect(find.text('N8101'), findsOneWidget);
      await tester.tap(find.text('11 节'));
      await tester.pumpAndSettle();
      expect(calls.last, (11, 11));
      await tester.tap(find.text('连续节次'));
      await tester.pumpAndSettle();
      Finder inSheet(String label) => find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(label),
      );
      await tester.tap(inSheet('2 节').first);
      await tester.pumpAndSettle();
      await tester.tap(inSheet('9 节').last);
      await tester.pumpAndSettle();
      expect(calls.last, (11, 11));
      await tester.tap(inSheet('查全程空闲的教室'));
      await tester.pumpAndSettle();
      expect(calls.last, (2, 9));
      expect(find.textContaining('8:55–19:45'), findsOneWidget);
      expect(find.text('N8101'), findsOneWidget);
      await tester.tap(find.text('按时段'));
      await tester.pumpAndSettle();
      expect(find.text('N8101'), findsNothing);
      expect(
        calls.length,
        8,
        reason: 'reuse completed blocks, not the exact query',
      );
    },
  );

  testWidgets('changing days abandons old queued work, not the new results', (
    tester,
  ) async {
    final gate = Completer<List<FreeRoom>>();
    final calls = <int>[];
    await _open(tester, (date, from, to) async {
      calls.add(date.day);
      if (date.day == 1) return gate.future;
      return [];
    });
    await tester.tap(find.text('明天'));
    await tester.pump();
    await tester.pump();
    expect(calls, [1]);
    gate.complete([_north]);
    await tester.pumpAndSettle();
    expect(calls, [1, 2, 2, 2, 2, 2]);
    expect(find.text('N8101'), findsNothing);
    expect(find.text('没有符合条件的空教室'), findsOneWidget);
  });

  testWidgets('same name on two campuses cannot create a false intersection', (
    tester,
  ) async {
    const south = FreeRoom(
      name: 'N8101',
      building: '南一教学楼',
      campus: '南校区',
      seats: 30,
      freeTimes: '',
    );
    await _open(tester, (_, from, to) async => from == 1 ? [_north] : [south]);
    await tester.pumpAndSettle();
    await tester.tap(find.text('北校区'));
    await tester.pumpAndSettle();
    expect(find.text('北八教学楼'), findsOneWidget);
    expect(find.text('南一教学楼'), findsNothing);
    await tester.tap(find.text('清空筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1-2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3-4'));
    await tester.pumpAndSettle();
    expect(find.text('没有符合条件的空教室'), findsOneWidget);
  });
}
