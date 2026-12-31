import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/errors.dart';
import '../data/ics_export.dart';
import '../data/models.dart';
import '../data/textbook_list.dart';
import 'layout.dart';
import 'widgets.dart';

class TextbookPage extends StatefulWidget {
  const TextbookPage({super.key, required this.classes, required this.fetch});
  final List<TeachingClass> classes;
  final Future<List<TextbookOption>> Function(String classId) fetch;

  @override
  State<TextbookPage> createState() => _TextbookPageState();
}

class _TextbookPageState extends State<TextbookPage> {
  final _rows = <TeachingClass, List<TextbookOption>>{};
  final _search = TextEditingController();
  List<BookEntry> _books = const [];
  bool _pending = true;
  bool _onlyUnordered = false;
  String? _failure;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    String? failure;
    for (final tc in widget.classes) {
      if (_rows.containsKey(tc)) continue;
      if (tc.teachingClassId.isEmpty ||
          (!tc.hasBook && tc.raw['hasBook'] == '0')) {
        _rows[tc] = const [];
        continue;
      }
      try {
        final books = await widget.fetch(tc.teachingClassId);
        if (!mounted) return;
        _rows[tc] = books;
      } on AppError catch (e) {
        if (!mounted) return;
        failure = e.message;
        if (e.isHardStop || e.kind == AppErrorKind.campusNetwork) break;
      }
    }
    setState(() {
      _books = BookEntry.group(_rows.entries.map((e) => (e.key, e.value)));
      _failure = failure;
      _pending = false;
    });
  }

  Future<void> _export(List<BookEntry> entries) async {
    try {
      final result = await exportTextFile(
        textbooksCsv(entries),
        '教材清单.csv',
        ExportKind.csv,
      );
      if (mounted &&
          (result == IcsExportOutcome.saved ||
              result == IcsExportOutcome.downloaded)) {
        showToast(context, '已导出 ${entries.length} 本教材');
      }
    } catch (_) {
      if (mounted) showToast(context, '无法导出文件，可改用复制书目', success: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim();
    final entries = _books
        .where(
          (e) =>
              (!_onlyUnordered || !e.ordered) &&
              (query.isEmpty || e.matches(query)),
        )
        .toList();
    final empty = _rows.entries
        .where((e) => e.value.isEmpty)
        .map((e) => e.key.courseName);
    final missing = widget.classes.length - _rows.length;
    return Scaffold(
      appBar: AppBar(title: const Text('教材清单')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kReadableMaxWidth),
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (_books.isNotEmpty) ...[
                  TextField(
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: '书名、作者、ISBN 或课程',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空',
                              icon: const Icon(Icons.clear),
                              onPressed: () => setState(_search.clear),
                            ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilterChip(
                        label: const Text('未订购'),
                        selected: _onlyUnordered,
                        onSelected: (value) =>
                            setState(() => _onlyUnordered = value),
                      ),
                      TextButton.icon(
                        onPressed: entries.isEmpty
                            ? null
                            : () => _copy(context, bibliography(entries)),
                        icon: const Icon(Icons.copy_outlined),
                        label: const Text('复制书目'),
                      ),
                      TextButton.icon(
                        onPressed: entries.isEmpty
                            ? null
                            : () => _export(entries),
                        icon: const Icon(Icons.file_download_outlined),
                        label: const Text('导出 CSV'),
                      ),
                    ],
                  ),
                  Text(
                    '当前 ${entries.length} 本 · 复制和导出仅包含当前结果',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (_pending)
                  const LinearProgressIndicator(semanticsLabel: '正在查询教材')
                else if (_failure case final error?)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('$missing 门课暂未查到结果'),
                    subtitle: Text(error),
                    trailing: TextButton(
                      onPressed: () {
                        setState(() => _pending = true);
                        _load();
                      },
                      child: const Text('重试'),
                    ),
                  ),
                if (!_pending && _failure == null && _books.isEmpty)
                  const EmptyState(
                    icon: Icons.menu_book_outlined,
                    title: '暂无教材信息',
                    subtitle: '请以任课教师通知为准。',
                  ),
                if (_books.isNotEmpty && entries.isEmpty)
                  const ListTile(title: Text('没有匹配的教材')),
                for (final entry in entries)
                  _BookTile(key: ObjectKey(entry), entry: entry),
                if (!_pending && empty.isNotEmpty)
                  Text(
                    '未列出教材：${empty.join('、')}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _copy(BuildContext context, String value) async {
  try {
    await Clipboard.setData(ClipboardData(text: value));
    if (context.mounted) showToast(context, '已复制');
  } on PlatformException {
    if (context.mounted) showToast(context, '无法访问剪贴板', success: false);
  }
}

class _BookTile extends StatelessWidget {
  const _BookTile({super.key, required this.entry});
  final BookEntry entry;

  @override
  Widget build(BuildContext context) {
    final book = entry.book;
    return Card(
      child: ExpansionTile(
        title: Text(entry.title),
        subtitle: Text(
          [
            if (entry.description.isNotEmpty) entry.description,
            '${entry.courses.join('、')}${entry.ordered ? ' · 已订购' : ''}',
          ].join('\n'),
        ),
        children: [
          for (final (label, value) in [
            ('书名', book.bookName),
            ('作者', book.author),
            ('ISBN', book.isbn),
          ])
            if (value.isNotEmpty)
              ListTile(
                title: Text(value),
                subtitle: Text(label),
                trailing: IconButton(
                  icon: const Icon(Icons.copy_outlined),
                  tooltip: '复制$label',
                  onPressed: () => _copy(context, value),
                ),
              ),
        ],
      ),
    );
  }
}
