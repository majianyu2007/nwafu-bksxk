import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/data/textbook_list.dart';
import 'package:nwafu_bksxk/ui/textbook_page.dart';

void main() {
  final a = TeachingClass.fromJson({
    'teachingClassID': 'A',
    'courseName': '程序设计',
  });
  final b = TeachingClass.fromJson({
    'teachingClassID': 'B',
    'courseName': '算法实验',
  });
  final book = TextbookOption.fromJson({
    'wid':
        '{"SM":"算法导论","ZZZ":"张老师","ISBN":"978-7-111-40701-0","XH":"private"}',
  });
  final second = TextbookOption(
    bookCode: 'C',
    bookName: '算法导论',
    isbn: '9787111407027',
  );

  test(
    'one row per edition, normalized ISBN, privacy and spreadsheet safety',
    () {
      final entries = BookEntry.group([
        (a, [book, second]),
        (
          b,
          [
            TextbookOption(
              bookCode: 'B',
              bookName: '算法导论',
              isbn: '9787111407010',
              raw: const {'SFDG': '1'},
            ),
          ],
        ),
      ]);
      expect(entries, hasLength(2));
      expect(entries.first.ordered, isTrue);
      expect(entries.first.courses, ['程序设计', '算法实验']);
      expect(entries.first.matches('978 7111407010'), isTrue);
      expect(entries.first.matches('张老师'), isTrue);
      expect(entries.first.matches('算法导论'), isTrue);
      expect(entries.first.matches('算法实验'), isTrue);
      expect(entries.last.matches('9787111407010'), isFalse);
      expect(
        bibliography(entries.take(1)),
        '《算法导论》 · 张老师 · ISBN 978-7-111-40701-0 · 程序设计、算法实验',
      );
      final csv = textbooksCsv(entries);
      expect(csv, startsWith('\uFEFF书名,作者,ISBN,出版社,课程,已订购\r\n'));
      expect(csv, contains('"978-7-111-40701-0","","程序设计、算法实验","是"\r\n'));
      expect(csv, isNot(contains('private')));
      final risky = TextbookOption(
        bookCode: 'D',
        bookName: '="A,B"',
        author: '作者\n甲',
      );
      expect(
        textbooksCsv(
          BookEntry.group([
            (a, [risky]),
          ]),
        ),
        contains('"\'=""A,B""","作者\n甲"'),
      );
    },
  );

  testWidgets('retry retains books and copy respects local ISBN filter', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final requests = <String>[];
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: TextbookPage(
          classes: [a, b],
          fetch: (id) async {
            requests.add(id);
            if (id == 'A') return [book];
            if (requests.length == 2) {
              throw AppError(AppErrorKind.serverError, message: '暂时不可用');
            }
            return [second];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂时不可用'), findsOneWidget);
    expect(find.text('算法导论'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(requests, ['A', 'B', 'B']);
    expect(find.text('算法导论'), findsNWidgets(2));
    await tester.enterText(find.byType(TextField), '9787111407010');
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制书目'));
    await tester.pump();
    expect(copied, '《算法导论》 · 张老师 · ISBN 978-7-111-40701-0 · 程序设计');
    await tester.tap(find.text('算法导论'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('复制ISBN'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('复制ISBN'));
    await tester.pump();
    expect(copied, '978-7-111-40701-0');
  });
}
