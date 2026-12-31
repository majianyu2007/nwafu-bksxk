import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../core/errors.dart';
import '../data/models.dart';
import 'layout.dart';
import 'portal_inbox_page.dart' show openPortalLink;
import 'widgets.dart';
import 'widgets/glass.dart';

enum BulletinSection { notices, problems }

/// Both lists are public. The home card is only a preview, not page zero.
class BulletinsPage extends ConsumerStatefulWidget {
  const BulletinsPage({super.key, required this.section});

  final BulletinSection section;

  @override
  ConsumerState<BulletinsPage> createState() => _BulletinsPageState();
}

class _BulletinsPageState extends ConsumerState<BulletinsPage> {
  final _search = TextEditingController();
  final _rows = <_Entry>[];
  int _nextPage = 0;
  int _total = 0;
  bool _loading = false;
  String? _error;
  String _query = '';

  bool get _problems => widget.section == BulletinSection.problems;
  bool get _hasMore => _rows.length < _total;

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

  // Search filters the loaded rows immediately. Only an explicit search
  // beyond them walks the remaining pages, never one request per keystroke.
  Future<void> _load({bool refresh = false, bool remaining = false}) async {
    if (_loading) return;
    final service = ref.read(publicInfoServiceProvider);
    setState(() {
      _loading = true;
      _error = null;
      if (refresh) _nextPage = 0;
    });
    try {
      if (_problems) {
        final problems = await service.fetchProblems();
        if (!mounted) return;
        _rows
          ..clear()
          ..addAll(problems.map(_Entry.problem));
      } else {
        do {
          final page = await service.fetchNoticePage(pageNumber: _nextPage);
          if (!mounted) return;
          setState(() {
            if (_nextPage == 0) _rows.clear();
            _rows.addAll(page.rows.map(_Entry.notice));
            _nextPage++;
            _total = page.rows.isEmpty ? _rows.length : page.totalCount;
          });
        } while (remaining && _query.isNotEmpty && _hasMore);
      }
    } on AppError catch (e) {
      _error = [e.message, if (e.hint != null) e.hint!].join(' ');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Widget _searchField() => TextField(
    controller: _search,
    textInputAction: TextInputAction.search,
    onChanged: (text) => setState(() => _query = text.trim().toLowerCase()),
    onSubmitted: (_) {
      if (_query.isNotEmpty && _hasMore) _load(remaining: true);
    },
    decoration: InputDecoration(
      labelText: _problems ? '搜索问题或答案' : '搜索标题、正文或附件名',
      prefixIcon: const Icon(Icons.search),
      suffixIcon: _search.text.isEmpty
          ? null
          : IconButton(
              tooltip: '清空搜索',
              onPressed: () => setState(() {
                _search.clear();
                _query = '';
              }),
              icon: const Icon(Icons.clear),
            ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final title = _problems ? '常见问题' : '选课公告';
    final searching = _query.isNotEmpty;
    final visible = searching
        ? _rows.where((row) => row.matches(_query)).toList()
        : _rows;
    final gutter = pageGutter(MediaQuery.sizeOf(context).width);

    Widget? status;
    if (_loading) {
      status = const LinearProgressIndicator();
    } else if (_error != null) {
      status = NoticeStrip(
        text: _error!,
        icon: Icons.cloud_off_outlined,
        error: true,
        action: TextButton(
          onPressed: () => _load(remaining: searching),
          child: const Text('重试'),
        ),
      );
    } else if (_hasMore) {
      status = Center(
        child: TextButton.icon(
          onPressed: () => _load(remaining: searching),
          icon: Icon(searching ? Icons.search : Icons.expand_more),
          label: Text(searching ? '搜索其余公告' : '加载更多公告'),
        ),
      );
    } else if (visible.isEmpty) {
      status = EmptyState(
        icon: searching ? Icons.search_off : Icons.inbox_outlined,
        title: searching ? '没有匹配的$title' : '暂无$title',
      );
    }

    // Keep errors and retries where the user requested the next page.
    final aboveList = searching || _nextPage == 0;
    final list = CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 4),
            child: _searchField(),
          ),
        ),
        if (_rows.isNotEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 8),
              child: Text(
                [
                  if (searching) '匹配 ${visible.length} 条',
                  _hasMore
                      ? '已加载 ${_rows.length} / $_total 条'
                      : '共 ${_rows.length} 条',
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        if (status != null && aboveList) SliverToBoxAdapter(child: status),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverList.builder(
            itemCount: visible.length,
            itemBuilder: (_, i) => BulletinTile._(visible[i]),
          ),
        ),
        if (status != null && !aboveList) SliverToBoxAdapter(child: status),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
    return AuroraBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: Text(title),
          actions: [
            IconButton(
              tooltip: '刷新',
              onPressed: _loading ? null : () => _load(refresh: true),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: kReadableMaxWidth),
              child: RefreshIndicator(
                onRefresh: () => _load(refresh: true),
                child: list,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// The site inserts content as HTML. Preserve paragraph breaks for reading,
// but don't render embedded links, images or other active content.
final _breaks = RegExp(
  r'<(?:br\b[^>]*|/(?:p|div|li|tr|h[1-6]))>',
  caseSensitive: false,
);
final _tags = RegExp(r'</?[a-zA-Z][^>]*>');
final _entities = RegExp(r'&(nbsp|lt|gt|amp|quot|#39);');

String _bodyText(String raw) {
  var text = raw;
  if (text.contains('<')) {
    text = text.replaceAll(_breaks, '\n').replaceAll(_tags, '');
  }
  if (text.contains('&')) {
    text = text.replaceAllMapped(
      _entities,
      (m) => switch (m[1]) {
        'nbsp' => ' ',
        'lt' => '<',
        'gt' => '>',
        'amp' => '&',
        'quot' => '"',
        _ => "'",
      },
    );
  }
  return text.trim();
}

class _Entry {
  _Entry.notice(Notice n)
    : notice = n,
      title = n.title,
      date = n.timeDescription.isEmpty ? n.publishTime : n.timeDescription,
      body = _bodyText(n.content);

  _Entry.problem(ProblemEntry p)
    : notice = null,
      title = p.title,
      date = p.timeDescription.isEmpty ? p.publishTime : p.timeDescription,
      body = _bodyText(p.content);

  final Notice? notice;
  final String title;
  final String date;
  final String body;

  bool matches(String query) =>
      title.toLowerCase().contains(query) ||
      body.toLowerCase().contains(query) ||
      (notice?.filename.toLowerCase().contains(query) ?? false);
}

/// Shared by the homepage preview and the complete lists.
class BulletinTile extends StatelessWidget {
  BulletinTile.notice(Notice n, {super.key, this.compact = false})
    : _entry = _Entry.notice(n);
  BulletinTile.problem(ProblemEntry p, {super.key, this.compact = false})
    : _entry = _Entry.problem(p);
  const BulletinTile._(this._entry) : compact = false;

  final _Entry _entry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final subtitle = _entry.notice == null
        ? (compact ? '' : _entry.body)
        : _entry.date;
    return ListTile(
      dense: compact,
      contentPadding: EdgeInsets.zero,
      title: Text(
        _entry.title,
        maxLines: compact ? 1 : null,
        overflow: compact ? TextOverflow.ellipsis : null,
      ),
      subtitle: subtitle.isEmpty
          ? null
          : Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Icon(
        (_entry.notice?.filename.isNotEmpty ?? false)
            ? Icons.attach_file
            : Icons.chevron_right,
      ),
      onTap: () {
        FocusScope.of(context).unfocus();
        showAdaptiveSheet<void>(
          context,
          scrollControlled: true,
          builder: (_) => _Reader(_entry),
        );
      },
    );
  }
}

final _detailProvider = FutureProvider.autoDispose.family<Notice?, String>(
  (ref, wid) => ref.watch(publicInfoServiceProvider).fetchNoticeDetail(wid),
);

class _Reader extends ConsumerWidget {
  const _Reader(this.entry);
  final _Entry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wid = entry.notice?.wid ?? '';
    final result = wid.isEmpty
        ? const AsyncData<Notice?>(null)
        : ref.watch(_detailProvider(wid));
    final detail = result.valueOrNull;
    final full = detail == null ? entry : _Entry.notice(detail);
    final date = full.date.isEmpty ? entry.date : full.date;
    final body = full.body.isEmpty ? entry.body : full.body;
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SelectableText(
                    full.title.isEmpty ? entry.title : full.title,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                const CloseButton(),
              ],
            ),
            if (date.isNotEmpty) Text(date, style: theme.textTheme.bodySmall),
            const SizedBox(height: 16),
            if (result.isLoading) const LinearProgressIndicator(),
            if (result.hasError)
              NoticeStrip(
                text: '公告详情加载失败',
                icon: Icons.cloud_off_outlined,
                error: true,
                margin: EdgeInsets.zero,
                action: TextButton(
                  onPressed: () => ref.invalidate(_detailProvider(wid)),
                  child: const Text('重试'),
                ),
              ),
            if (body.isNotEmpty)
              SelectableText(
                body,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.65),
              )
            else if (!result.isLoading && !result.hasError)
              const Text('暂无内容'),
            if (detail != null &&
                detail.wid == wid &&
                detail.filename.isNotEmpty) ...[
              const Divider(height: 32),
              SelectableText('附件：${detail.filename}'),
              if (ref
                      .watch(publicInfoServiceProvider)
                      .noticeAttachmentUri(detail)
                  case final uri?)
                TextButton.icon(
                  onPressed: () => openPortalLink(context, uri),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('在浏览器中下载附件'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
