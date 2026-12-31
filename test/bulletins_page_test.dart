import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/data/api_client.dart';
import 'package:nwafu_bksxk/data/info_service.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/ui/bulletins_page.dart';

class _PublicClient extends ApiClient {
  _PublicClient(this.answers, {super.origin = Env.defaultOrigin});

  final List<Map<String, dynamic>> answers;
  final calls = <(String, Map<String, dynamic>?)>[];

  @override
  Future<ApiResult> getJson(
    String path, {
    Map<String, dynamic>? query,
    bool auth = true,
    bool addTimestamp = true,
    bool allowRelogin = true,
  }) async {
    expect(auth, isFalse);
    expect(addTimestamp, isTrue);
    calls.add((path, query));
    return ApiResult.fromJson(answers.removeAt(0));
  }
}

Future<void> _open(
  WidgetTester tester,
  _PublicClient client,
  BulletinSection section,
) async {
  addTearDown(client.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        publicInfoServiceProvider.overrideWithValue(InfoService(client)),
      ],
      child: MaterialApp(home: BulletinsPage(section: section)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test(
    'download uses only the official template and a single safe notice id',
    () {
      final official = _PublicClient([]);
      final other = _PublicClient(
        [],
        origin: '${Env.defaultOrigin}.example.org',
      );
      addTearDown(official.close);
      addTearDown(other.close);
      final service = InfoService(official);
      final notice = Notice(
        wid: 'AB-12_3',
        title: '选课',
        filename: 'https://other.test/a',
      );
      expect(
        service.noticeAttachmentUri(notice).toString(),
        'https://bksxk.nwafu.edu.cn/xsxkapp/sys/xsxkapp/publicinfo/downfile.do?tzggwid=AB-12_3',
      );
      expect(InfoService(other).noticeAttachmentUri(notice), isNull);
      expect(
        service.noticeAttachmentUri(Notice(wid: 'AB', title: '无附件')),
        isNull,
      );
      for (final id in [
        '',
        'a&next=b',
        '../file',
        'a#b',
        'https://other.test',
      ]) {
        expect(
          service.noticeAttachmentUri(
            Notice(wid: id, title: '公告', filename: 'a.pdf'),
          ),
          isNull,
        );
      }
    },
  );

  testWidgets('search walks later notice pages and opens the matched detail', (
    tester,
  ) async {
    final client = _PublicClient([
      for (var page = 0; page < 3; page++)
        {
          'code': '1',
          'totalCount': '21',
          'dataList': [
            for (var i = page * 10; i < (page + 1) * 10 && i < 21; i++)
              {
                'wid': 'n$i',
                'title': '公告$i',
                'content': i == 20 ? '补选FAQ' : '正选',
              },
          ],
        },
      {
        'code': '1',
        'data': {
          'wid': 'n20',
          'title': '补选安排',
          'content': '<p>时间&amp;地点</p>见附件',
          'filename': '安排.pdf',
        },
      },
    ]);
    await _open(tester, client, BulletinSection.notices);
    expect(client.calls.single.$1, '/sys/xsxkapp/publicinfo/notice.do');
    expect(client.calls.single.$2, {'pageNumber': '0', 'pageSize': '10'});
    await tester.enterText(find.byType(TextField), 'faq');
    await tester.pump();
    expect(find.text('公告0'), findsNothing);
    await tester.tap(find.text('搜索其余公告'));
    await tester.pumpAndSettle();
    expect(client.calls.map((call) => call.$2?['pageNumber']), ['0', '1', '2']);
    expect(find.text('搜索其余公告'), findsNothing);
    await tester.tap(find.text('公告20'));
    await tester.pumpAndSettle();
    expect(client.calls.last.$1, Api.noticeView);
    expect(client.calls.last.$2?['wid'], 'n20');
    expect(find.text('时间&地点\n见附件'), findsOneWidget);
    expect(find.text('在浏览器中下载附件'), findsOneWidget);
  });

  testWidgets(
    'failed next page keeps prior notices and retries the same page',
    (tester) async {
      final client = _PublicClient([
        {
          'code': '1',
          'totalCount': 2,
          'dataList': [
            {'wid': 'a', 'title': '近期公告'},
          ],
        },
        {'code': '0', 'msg': '暂时无法读取公告'},
        {
          'code': '1',
          'totalCount': 2,
          'dataList': [
            {'wid': 'b', 'title': '往期公告'},
          ],
        },
      ]);
      await _open(tester, client, BulletinSection.notices);
      await tester.tap(find.text('加载更多公告'));
      await tester.pumpAndSettle();
      expect(find.text('近期公告'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(client.calls.map((call) => call.$2?['pageNumber']), [
        '0',
        '1',
        '1',
      ]);
      expect(find.text('往期公告'), findsOneWidget);
      expect(find.text('加载更多公告'), findsNothing);
    },
  );

  testWidgets('all FAQs including null ids can be searched and read locally', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(375, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = _PublicClient([
      {
        'code': '1',
        'dataList': [
          for (var i = 0; i < 12; i++)
            {
              'wid': null,
              'title': '问题$i',
              'content': i == 11 ? '联系教务处' : '查看公告',
            },
        ],
      },
    ]);
    await _open(tester, client, BulletinSection.problems);
    await tester.enterText(find.byType(TextField), '教务处');
    await tester.pumpAndSettle();
    expect(find.text('问题0'), findsNothing);
    await tester.tap(find.text('问题11'));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((w) => w is SelectableText && w.data == '联系教务处'),
      findsOneWidget,
    );
    expect(client.calls.single.$1, '/sys/xsxkapp/publicinfo/problem.do');
    expect(client.calls.single.$2, isNull);
  });
}
