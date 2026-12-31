import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/edu_providers.dart';
import '../core/errors.dart';
import '../core/web_env.dart';
import '../data/portal_service.dart';
import 'degree_page.dart';
import 'edu_login_page.dart';
import 'free_rooms_page.dart';
import 'grades_page.dart';
import 'layout.dart';
import 'library_page.dart';
import 'portal_inbox_page.dart';
import 'timetable_page.dart';
import 'widgets/glass.dart';

/// Filter native destinations locally. Only an explicit search sends the
/// keyword to 一网通办; opening an app always stays a separate user action.
class CampusServicesPage extends ConsumerStatefulWidget {
  const CampusServicesPage({super.key});

  @override
  ConsumerState<CampusServicesPage> createState() => _CampusServicesPageState();
}

class _CampusServicesPageState extends ConsumerState<CampusServicesPage> {
  static const _shortcuts = [
    (Icons.calendar_today_outlined, '我的课表', '课程表 考试安排 调课', _TimetableRoute()),
    (
      Icons.assessment_outlined,
      '成绩',
      '成绩查询 绩点 gpa',
      AuroraBackground(child: GradesPage()),
    ),
    (Icons.meeting_room_outlined, '空教室', '空闲教室 自习', FreeRoomsPage()),
    (Icons.school_outlined, '学业进度', '培养方案 学分 毕业', DegreePage()),
    (Icons.local_library_outlined, '图书馆', '座位预约 研讨室 入馆码', LibraryPage()),
    (Icons.mark_email_unread_outlined, '校园消息', '通知 公告 待办', PortalInboxPage()),
  ];

  final _controller = TextEditingController();
  String _query = '';
  int _request = 0;
  bool _loading = false;
  List<PortalApp>? _apps;
  AppError? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _change(String value) {
    setState(() {
      _request++;
      _query = value.trim();
      _apps = null;
      _error = null;
      _loading = false;
    });
  }

  void _clear() {
    _controller.clear();
    _change('');
  }

  Future<void> _search() async {
    if (_query.isEmpty || _loading || !isPortalSearchBridgeReady) return;
    if (!ref.read(eduSessionProvider).signedIn) return;
    FocusScope.of(context).unfocus();
    final session = ref.read(eduSessionProvider.notifier);
    final epoch = session.epoch;
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
      _apps = null;
    });
    List<PortalApp>? apps;
    AppError? error;
    try {
      apps = await ref.read(eduClientProvider).portal.searchApps(_query);
    } on AppError catch (e) {
      error = e;
    }
    if (!mounted || request != _request) return;
    if (!session.isCurrent(epoch)) {
      _clear();
      return;
    }
    setState(() {
      _apps = apps;
      _error = error;
      _loading = false;
    });
  }

  void _openPortal() {
    const lite = '$kNewEhallOrigin/ywtb-portal/Lite/index.html';
    final url = _query.isEmpty
        ? lite
        : '$lite#/search?searchText=${Uri.encodeComponent(_query)}';
    openPortalLink(context, Uri.parse(url));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(eduSessionProvider.select((s) => s.account?.username), (
      previous,
      next,
    ) {
      if (previous != null && previous != next) _clear();
    });
    final signedIn = ref.watch(eduSessionProvider.select((s) => s.signedIn));
    final theme = Theme.of(context);
    final needle = _query.toLowerCase();
    final shortcuts = [
      for (final (icon, name, keywords, page) in _shortcuts)
        if (needle.isEmpty ||
            name.contains(needle) ||
            keywords.contains(needle))
          GlassCard(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
            onTap: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => page)),
            child: Row(
              children: [
                Icon(icon, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(child: Text(name, style: theme.textTheme.titleSmall)),
              ],
            ),
          ),
    ];
    final apps = _apps;
    return AuroraBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          title: const Text('校园服务'),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: kReadableMaxWidth),
              child: CustomScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: pageGutter(MediaQuery.sizeOf(context).width),
                      vertical: 12,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _controller,
                                  textInputAction: TextInputAction.search,
                                  onChanged: _change,
                                  onSubmitted: (_) => _search(),
                                  decoration: InputDecoration(
                                    labelText: '搜索校园服务',
                                    hintText: '课表、培养方案、校园卡…',
                                    suffixIcon: _controller.text.isEmpty
                                        ? null
                                        : IconButton(
                                            tooltip: '清空',
                                            onPressed: _clear,
                                            icon: const Icon(Icons.clear),
                                          ),
                                  ),
                                ),
                              ),
                              if (signedIn && isPortalSearchBridgeReady) ...[
                                const SizedBox(width: 8),
                                IconButton.filled(
                                  tooltip: '搜索一网通办',
                                  onPressed: _query.isEmpty || _loading
                                      ? null
                                      : _search,
                                  icon: const Icon(Icons.search),
                                ),
                              ],
                            ],
                          ),
                          if (shortcuts.isNotEmpty) ...[
                            const SizedBox(height: 24),
                            Text('常用服务', style: theme.textTheme.titleMedium),
                            const SizedBox(height: 12),
                            AdaptiveGrid(
                              minColumnWidth: 136,
                              maxColumns: 3,
                              children: shortcuts,
                            ),
                          ],
                          const SizedBox(height: 20),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text('一网通办', style: theme.textTheme.titleMedium),
                              TextButton.icon(
                                onPressed: _openPortal,
                                icon: const Icon(Icons.open_in_new, size: 18),
                                label: Text(_query.isEmpty ? '打开官网' : '在官网搜索'),
                              ),
                            ],
                          ),
                          _portalStatus(signedIn),
                        ],
                      ),
                    ),
                  ),
                  if (apps != null)
                    SliverList.builder(
                      itemCount: apps.length,
                      itemBuilder: (_, index) {
                        final app = apps[index];
                        final url = app.url;
                        final subtitle = app.unavailable ?? app.description;
                        return ListTile(
                          title: Text(app.name),
                          subtitle: subtitle.isEmpty ? null : Text(subtitle),
                          enabled: url != null,
                          trailing: Icon(
                            url == null
                                ? Icons.lock_outline
                                : Icons.open_in_new,
                            size: 20,
                          ),
                          onTap: url == null
                              ? null
                              : () => openPortalLink(context, url),
                        );
                      },
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 24)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _portalStatus(bool signedIn) {
    if (!isPortalSearchBridgeReady) {
      return const ListTile(
        title: Text('网页版搜索需要更新桥接脚本'),
        subtitle: Text('更新后刷新页面，或直接在官网搜索。'),
        onTap: openWebBridgeInstaller,
        trailing: Icon(Icons.download_outlined),
      );
    }
    if (!signedIn) {
      return ListTile(
        title: const Text('登录统一身份认证'),
        subtitle: const Text('登录后可在这里搜索一网通办服务。'),
        onTap: () => pushEduLogin(context),
        trailing: const Icon(Icons.chevron_right),
      );
    }
    if (_loading) {
      return const LinearProgressIndicator(semanticsLabel: '正在搜索一网通办');
    }
    if (_error case final error?) {
      final expired =
          error.kind == AppErrorKind.sessionExpired ||
          error.kind == AppErrorKind.account;
      return ListTile(
        title: Text(error.message),
        subtitle: error.hint == null ? null : Text(error.hint!),
        trailing: TextButton(
          onPressed: expired ? () => pushEduLogin(context) : _search,
          child: Text(expired ? '重新登录' : '重试'),
        ),
      );
    }
    if (_apps case final apps?) {
      return Text(
        apps.isEmpty
            ? '没有匹配的在线服务，可到官网查找办事指南。'
            : '找到 ${apps.length} 项服务，点击后在浏览器中打开。',
        style: Theme.of(context).textTheme.bodySmall,
      );
    }
    if (_query.isNotEmpty) {
      return TextButton.icon(
        onPressed: _search,
        icon: const Icon(Icons.search),
        label: Text('搜索“$_query”'),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final keyword in const ['培养方案', '校园卡', '奖学金', '证明'])
          ActionChip(
            label: Text(keyword),
            onPressed: () {
              _controller.text = keyword;
              _change(keyword);
              _search();
            },
          ),
      ],
    );
  }
}

/// The timetable is normally embedded in the shell, without a back button.
class _TimetableRoute extends StatelessWidget {
  const _TimetableRoute();

  @override
  Widget build(BuildContext context) => AuroraBackground(
    child: Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('我的课表'),
      ),
      body: const TimetablePage(),
    ),
  );
}
