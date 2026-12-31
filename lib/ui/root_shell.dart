/// Academic shell with an offline timetable and independent selection sessions.
library;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/auto_selection_login.dart';
import '../app/monitor_providers.dart';
import '../app/edu_providers.dart';
import '../app/providers.dart';
import '../core/constants.dart' show Env;
import '../core/web_env.dart';
import '../data/background.dart';
import '../data/models.dart';
import '../data/notifications.dart';
import 'campus_services_page.dart';
import 'courses_page.dart';
import 'degree_page.dart';
import 'free_rooms_page.dart';
import 'home_page.dart';
import 'grades_page.dart';
import 'library_page.dart';
import 'portal_inbox_page.dart';
import 'settings_page.dart';
import 'timetable_page.dart';
import 'layout.dart';
import 'login_page.dart';
import 'monitor_page.dart';
import 'relogin_dialog.dart';
import 'selected_page.dart';
import 'me_page.dart';
import 'batch_pick_dialog.dart';
import 'widgets.dart';
import 'widgets/glass.dart';
import 'update_widgets.dart';

class RootShell extends ConsumerStatefulWidget {
  const RootShell({super.key});

  @override
  ConsumerState<RootShell> createState() => _RootShellState();
}

class _RootShellState extends ConsumerState<RootShell>
    with WidgetsBindingObserver
    implements BackgroundHost {
  int _index = 0;
  int _courseIndex = 0;
  final _visitedTabs = <int>{0};
  final _onboarded = <String>{};
  final _onboardingInFlight = <String>{};
  final _unsuccessfulChecked = <String>{};
  final _reloginShowing = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationService.instance.init(onTap: _openNotificationTarget);
    AppBackground.instance.attach(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _afterSignIn();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(classReminderProvider.notifier).reschedule();
    }
  }

  @override
  void showApp() {
    if (mounted) setState(() {});
  }

  @override
  void quitApp() {
    for (final id in ref.read(signedInAccountsProvider)) {
      ref.read(sessionScopeProvider(id)).engine.stop();
    }
  }

  @override
  String get statusLine {
    var running = 0;
    for (final id in ref.read(signedInAccountsProvider)) {
      if (ref.read(sessionScopeProvider(id)).engine.isRunning) running++;
    }
    return running == 0 ? '' : '$running 个账号监控中';
  }

  /// Runs once per signed-in account: the round picker and the 落选 popup,
  /// in that order, as the official site does after login.
  Future<void> _afterSignIn() async {
    final id = ref.read(activeAccountIdProvider);
    if (id == null || !mounted) return;
    if (!_onboardingInFlight.add(id)) return;
    try {
      // Collect this account's monitor events from now on, not from the first
      // time the Monitor tab builds.
      ref.read(monitorLogOfProvider(id));
      if (_onboarded.add(id)) {
        final batches = ref.read(sessionControllerProvider(id)).batches;
        if (batches.isNotEmpty && mounted) {
          await showBatchPickDialog(context, ref);
        }
      }
      if (!mounted) return;
      if (_unsuccessfulChecked.add(id)) await _checkUnsuccessful(id);
    } finally {
      _onboardingInFlight.remove(id);
    }
  }

  Future<void> _openCommandPalette() async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => _CommandPaletteDialog(
        onSelectTab: (tab, {int? courseSubTab}) {
          Navigator.pop(ctx);
          _selectPage(tab);
          if (courseSubTab != null && mounted) {
            setState(() => _courseIndex = courseSubTab);
          }
        },
        onPushPage: (page) {
          Navigator.pop(ctx);
          Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => page),
          );
        },
        onToggleTheme: () {
          Navigator.pop(ctx);
          final cur = ref.read(themeControllerProvider).mode;
          final next = cur == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
          ref.read(themeControllerProvider.notifier).setMode(next);
          showToast(context, next == ThemeMode.dark ? '已切换到深色模式' : '已切换到浅色模式');
        },
        onSyncTimetable: () {
          Navigator.pop(ctx);
          _selectPage(0);
          ref.read(timetableProvider.notifier).sync();
          showToast(context, '正在同步课表…');
        },
      ),
    );
  }

  /// The official grab page opens a 落选课程提醒 popup listing the rows the
  /// student has not acknowledged (unsuccessful.do isRead=0) and posts their
  /// wids back on 确认. The app does the same, and also remembers the wids
  /// locally so the popup never repeats for rows the server keeps sending.
  Future<void> _checkUnsuccessful(String id) async {
    final session = ref.read(sessionControllerProvider(id));
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) return;
    final scope = ref.read(sessionScopeProvider(id));
    final storage = ref.read(storageProvider);
    List<UnsuccessfulEntry> rows;
    try {
      rows = await scope.course.fetchUnsuccessful(
        studentCode: student.studentCode,
        batchCode: batch.code,
      );
    } catch (_) {
      return;
    }
    final acked = storage.acknowledgedUnsuccessful(id);
    rows = rows.where((r) => !r.confirmed && !acked.contains(r.wid)).toList();
    if (rows.isEmpty || !mounted) return;
    NotificationService.instance.unsuccessful(
      count: rows.length,
      first: rows.first.displayTitle,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _UnsuccessfulDialog(rows: rows),
    );
    if (confirmed != true) return;
    final wids = rows.map((r) => r.wid).where((w) => w.isNotEmpty).toList();
    await storage.addAcknowledgedUnsuccessful(id, wids);
    try {
      await scope.course.acknowledgeUnsuccessful(
        studentCode: student.studentCode,
        wids: wids,
      );
    } catch (_) {
      // Remembered locally either way; the server copy is best effort.
    }
  }

  /// Ask for a login without tearing the shell down. One dialog per account.
  Future<void> _showRelogin(String id) async {
    if (!mounted || !_reloginShowing.add(id)) return;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ReloginDialog(accountId: id),
      );
    } finally {
      _reloginShowing.remove(id);
    }
  }

  void _openNotificationTarget(String? payload) {
    if (!mounted) return;
    if (payload == 'selected') setState(() => _courseIndex = 1);
    _selectPage(notificationDestinationIndex(payload));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    NotificationService.instance.detachTapHandler(_openNotificationTarget);
    AppBackground.instance.detach(this);
    super.dispose();
  }

  void _selectPage(int index) {
    final added = _visitedTabs.add(index);
    if (_index != index || added) setState(() => _index = index);
    _maybeAutoSignIn();
  }

  void _stepTextScale(double delta) {
    const stops = [0.85, 1.0, 1.15, 1.3, 1.45, 1.6];
    final current = ref.read(textScaleProvider);
    if (delta == 0) {
      ref.read(textScaleProvider.notifier).set(1.0);
      return;
    }
    var bestIdx = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < stops.length; i++) {
      final d = (stops[i] - current).abs();
      if (d < bestDist) {
        bestDist = d;
        bestIdx = i;
      }
    }
    final nextIdx = (bestIdx + (delta > 0 ? 1 : -1)).clamp(0, stops.length - 1);
    ref.read(textScaleProvider.notifier).set(stops[nextIdx]);
  }

  /// 一次登录: opening 课程 or 抢课 with no selection account signs in with
  /// the unified identity's saved password (once per identity per run).
  void _maybeAutoSignIn() {
    if ((_index == 1 || _index == 2) &&
        ref.read(activeAccountIdProvider) == null) {
      ref.read(autoSelectionLoginProvider.notifier).ensure();
    }
  }

  Future<void> _addAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const LoginPage(addingAccount: true),
      ),
    );
    if (mounted) _afterSignIn();
  }

  void _switchAccount(String id) {
    ref.read(activeAccountIdProvider.notifier).state = id;
  }

  @override
  Widget build(BuildContext context) {
    final signedIn = ref.watch(signedInAccountsProvider);
    _onboarded.removeWhere((id) => !signedIn.contains(id));
    _unsuccessfulChecked.removeWhere((id) => !signedIn.contains(id));
    final activeId = ref.watch(activeAccountIdProvider);
    final multi = ref.watch(multiAccountProvider);
    ref.listen<String?>(activeAccountIdProvider, (previous, next) {
      if (next != null && next != previous) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _afterSignIn());
      }
    });
    // The identity may sign in while 课程 / 抢课 is already open.
    ref.listen<String?>(
      eduSessionProvider.select((s) => s.signedIn ? s.account?.username : null),
      (previous, next) {
        if (next != null && next != previous) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => mounted ? _maybeAutoSignIn() : null,
          );
        }
      },
    );
    ref.watch(backgroundDriverProvider);
    ref.watch(eduLifecycleProvider);
    for (final id in signedIn) {
      // Keep every account's notification bridge alive, and watch its phase
      // so a dropped session asks for a login even when it is not on screen.
      ref.watch(notificationBridgeProvider(id));
      ref.listen<AuthPhase>(
        sessionControllerProvider(id).select((s) => s.phase),
        (_, next) {
          if (next == AuthPhase.expired) _showRelogin(id);
        },
      );
    }
    // Pages are rebuilt from scratch when the shown account changes so no
    // per-page state (loaded lists, selection) leaks between accounts.
    final pages = [
      const TimetablePage(),
      activeId == null
          ? _SelectionSignIn(onLogin: _addAccount)
          : Column(
              children: [
                LayoutBuilder(
                  builder: (context, c) {
                    final narrow = c.maxWidth < 380;
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: SegmentedButton<int>(
                          style: narrow
                              ? const ButtonStyle(
                                  visualDensity: VisualDensity.compact,
                                  padding: WidgetStatePropertyAll(
                                    EdgeInsets.symmetric(horizontal: 10),
                                  ),
                                )
                              : null,
                          segments: const [
                            ButtonSegment(value: 0, label: Text('选课查询')),
                            ButtonSegment(value: 1, label: Text('已选课程')),
                            ButtonSegment(value: 2, label: Text('选课概览')),
                          ],
                          selected: {_courseIndex},
                          onSelectionChanged: (value) =>
                              setState(() => _courseIndex = value.first),
                        ),
                      ),
                    );
                  },
                ),
                Expanded(
                  child: switch (_courseIndex) {
                    1 => SelectedPage(key: ValueKey('selected-$activeId')),
                    2 => HomePage(key: ValueKey('overview-$activeId')),
                    _ => CoursesPage(key: ValueKey('courses-$activeId')),
                  },
                ),
              ],
            ),
      activeId == null
          ? _SelectionSignIn(onLogin: _addAccount)
          : MonitorPage(key: ValueKey('monitor-$activeId')),
      const GradesPage(),
      const MePage(),
    ];

    final isApple =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        SingleActivator(
          LogicalKeyboardKey.digit1,
          meta: isApple,
          control: !isApple,
        ): () => _selectPage(0),
        SingleActivator(
          LogicalKeyboardKey.digit2,
          meta: isApple,
          control: !isApple,
        ): () => _selectPage(1),
        SingleActivator(
          LogicalKeyboardKey.digit3,
          meta: isApple,
          control: !isApple,
        ): () => _selectPage(2),
        SingleActivator(
          LogicalKeyboardKey.digit4,
          meta: isApple,
          control: !isApple,
        ): () => _selectPage(3),
        SingleActivator(
          LogicalKeyboardKey.digit5,
          meta: isApple,
          control: !isApple,
        ): () => _selectPage(4),
        SingleActivator(
          LogicalKeyboardKey.equal,
          meta: isApple,
          control: !isApple,
        ): () => _stepTextScale(1),
        SingleActivator(
          LogicalKeyboardKey.minus,
          meta: isApple,
          control: !isApple,
        ): () => _stepTextScale(-1),
        SingleActivator(
          LogicalKeyboardKey.digit0,
          meta: isApple,
          control: !isApple,
        ): () => _stepTextScale(0),
        SingleActivator(
          LogicalKeyboardKey.keyK,
          meta: isApple,
          control: !isApple,
        ): _openCommandPalette,
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
        final textScale = layoutTextScale(context);
        final isLandscapeCompact =
            constraints.maxWidth >= 600 &&
            constraints.maxHeight < 560 * textScale;
        final useRail =
            isLandscapeCompact ||
            (constraints.maxWidth >= kRailBreakpoint &&
                constraints.maxHeight >= 560 * textScale);
        final tabs = multi && (_index == 1 || _index == 2)
            ? AccountTabs(
                signedIn: signedIn,
                activeId: activeId,
                onSwitch: _switchAccount,
                onAdd: _addAccount,
                onClose: (id) async {
                  _onboarded.remove(id);
                  _unsuccessfulChecked.remove(id);
                  await leaveAccount(ref, id);
                },
              )
            : null;
        final content = SafeArea(
          bottom: false,
          child: Column(
            children: [
              if (tabs != null) tabs,
              const UpdateNoticeBanner(),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: kContentMaxWidth,
                    ),
                    child: SizedBox.expand(
                      child: IndexedStack(
                        index: _index,
                        children: [
                          // Lazy tab mounting keeps cold-start memory and
                          // provider subscriptions lean; once visited, a tab
                          // stays alive in the stack. The timetable and grades
                          // pad themselves so they scroll behind the floating
                          // bar; the rest stop above it.
                          for (var i = 0; i < pages.length; i++)
                            !_visitedTabs.contains(i)
                                ? const SizedBox.shrink()
                                : (i == 0 || i == 3
                                    ? pages[i]
                                    : SafeArea(top: false, child: pages[i])),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );

        final destinations = [
          (
            const Icon(Icons.calendar_view_week_outlined),
            const Icon(Icons.calendar_view_week),
            '课表',
          ),
          (
            const Icon(Icons.menu_book_outlined),
            const Icon(Icons.menu_book),
            '课程',
          ),
          (
            const _MonitorIcon(selected: false),
            const _MonitorIcon(selected: true),
            '抢课',
          ),
          (const Icon(Icons.school_outlined), const Icon(Icons.school), '成绩'),
          (const Icon(Icons.person_outline), const Icon(Icons.person), '我的'),
        ];

        if (useRail) {
          final extended =
              !isLandscapeCompact &&
              constraints.maxWidth >= kExtendedRailBreakpoint * textScale;
          return AuroraBackground(
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: Row(
                children: [
                  SafeArea(
                    right: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        isLandscapeCompact ? 8 : 12,
                        isLandscapeCompact ? 6 : 12,
                        0,
                        isLandscapeCompact ? 6 : 12,
                      ),
                      child: GlassSurface(
                        shadow: true,
                        borderRadius: BorderRadius.circular(
                          isLandscapeCompact ? 22 : 28,
                        ),
                        child: LayoutBuilder(
                          builder: (context, railConstraints) =>
                              SingleChildScrollView(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: railConstraints.maxHeight,
                                  ),
                                  child: IntrinsicHeight(
                                    child: NavigationRail(
                                      backgroundColor: Colors.transparent,
                                      extended: extended,
                                      minWidth: isLandscapeCompact ? 64 : 72,
                                      minExtendedWidth: 196,
                                      selectedIndex: _index,
                                      onDestinationSelected: _selectPage,
                                      labelType: extended
                                          ? NavigationRailLabelType.none
                                          : isLandscapeCompact
                                              ? NavigationRailLabelType.selected
                                              : NavigationRailLabelType.all,
                                      indicatorColor: Theme.of(context)
                                          .colorScheme
                                          .primary
                                          .withValues(alpha: 0.16),
                                      leading: isLandscapeCompact
                                          ? null
                                          : Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    vertical: 10,
                                                  ),
                                              child: Image.asset(
                                                'assets/icons/tray_color_256.png',
                                                width: 36,
                                                height: 36,
                                              ),
                                            ),
                                      destinations: [
                                        for (final (icon, selected, label)
                                            in destinations)
                                          NavigationRailDestination(
                                            icon: icon,
                                            selectedIcon: selected,
                                            label: Text(label),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(child: content),
                ],
              ),
            ),
          );
        }

        return AuroraBackground(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            // The course pager and the last teaching class must stay tappable.
            extendBody: _index != 1,
            body: content,
            bottomNavigationBar: GlassCapsuleNavBar(
              selectedIndex: _index,
              onSelected: _selectPage,
              items: [
                for (final (icon, selected, label) in destinations)
                  GlassNavItem(
                    icon: icon,
                    selectedIcon: selected,
                    label: label,
                  ),
              ],
            ),
          ),
        );
      },
    ),
      ),
    );
  }
}

class _SelectionSignIn extends ConsumerWidget {
  const _SelectionSignIn({required this.onLogin});
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final auto = ref.watch(autoSelectionLoginProvider);
    final edu = ref.watch(eduSessionProvider).account;
    final unified = edu != null && !edu.usePasskey;
    if (needsSelectionBridgeUpdate &&
        ref.watch(storageProvider).origin() == Env.defaultOrigin) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('选课需要更新桥接脚本', style: theme.textTheme.titleLarge),
              const SizedBox(height: 12),
              const Text('旧脚本无法保留选课会话。请更新到 v$kRecommendedWebBridgeVersion 或更新版本，然后刷新本页。',
                  textAlign: TextAlign.center),
              const SizedBox(height: 16),
              const FilledButton(
                onPressed: openWebBridgeInstaller,
                child: Text('更新桥接脚本'),
              ),
            ],
          ),
        ),
      );
    }
    void retry() =>
        ref.read(autoSelectionLoginProvider.notifier).ensure(force: true);
    if (auto.running) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const LinearProgressIndicator(),
                const SizedBox(height: 16),
                Text(
                  '正在登录选课系统…',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  auto.attempt > 1
                      ? '用统一身份认证的账号，验证码第 ${auto.attempt} 次识别'
                      : '用统一身份认证的账号',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.menu_book_outlined,
                size: 56,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 24),
              Text('选课与抢课', style: theme.textTheme.headlineSmall),
              const SizedBox(height: 12),
              if (auto.phase == AutoSelectionPhase.failed) ...[
                NoticeStrip(
                  text: auto.message,
                  icon: Icons.error_outline,
                  error: true,
                  margin: EdgeInsets.zero,
                ),
                const SizedBox(height: 12),
              ],
              const Text(
                '登录本科选课系统后，即可查询课程、查看已选结果和创建抢课监控。\n'
                '选课系统和统一身份认证用同一个学号和密码，需要校园网。',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 24),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  if (unified && auto.phase == AutoSelectionPhase.failed)
                    FilledButton.icon(
                      onPressed: retry,
                      icon: const Icon(Icons.refresh),
                      label: const Text('再试一次'),
                    ),
                  if (unified && auto.phase == AutoSelectionPhase.failed)
                    OutlinedButton.icon(
                      onPressed: onLogin,
                      icon: const Icon(Icons.login),
                      label: const Text('手动登录'),
                    )
                  else
                    FilledButton.icon(
                      onPressed: onLogin,
                      icon: const Icon(Icons.login),
                      label: const Text('登录选课系统'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Browser-style account tabs across the top: one tab per signed-in account
/// (initial, name, a green dot while its monitor runs, red when its session
/// expired), a close button on the active tab, and a "+" tab.
class AccountTabs extends ConsumerWidget {
  const AccountTabs({
    super.key,
    required this.signedIn,
    required this.activeId,
    required this.onSwitch,
    required this.onAdd,
    required this.onClose,
  });

  final List<String> signedIn;
  final String? activeId;
  final ValueChanged<String> onSwitch;
  final VoidCallback onAdd;
  final ValueChanged<String> onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 24 + MediaQuery.textScalerOf(context).scale(24),
      color: scheme.surfaceContainer,
      child: Row(
        children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(8, 6, 4, 0),
              children: [
                for (final id in signedIn)
                  _AccountTab(
                    id: id,
                    selected: id == activeId,
                    onTap: () => onSwitch(id),
                    onClose: () => _confirmClose(context, ref, id),
                  ),
              ],
            ),
          ),
          IconButton(
            tooltip: '添加账号',
            icon: const Icon(Icons.add),
            onPressed: onAdd,
          ),
        ],
      ),
    );
  }

  Future<void> _confirmClose(
    BuildContext context,
    WidgetRef ref,
    String id,
  ) async {
    final s = ref.read(sessionControllerProvider(id));
    final running = ref.read(sessionScopeProvider(id)).engine.isRunning;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('退出 ${s.displayName}'),
        content: Text(running ? '该账号的监控正在运行，退出后会停止。' : '退出该账号的登录？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('退出'),
          ),
        ],
      ),
    );
    if (ok == true) onClose(id);
  }
}

class _AccountTab extends ConsumerWidget {
  const _AccountTab({
    required this.id,
    required this.selected,
    required this.onTap,
    required this.onClose,
  });
  final String id;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final s = ref.watch(sessionControllerProvider(id));
    final expired = s.phase == AuthPhase.expired;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Material(
        color: selected ? scheme.surface : Colors.transparent,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
        child: InkWell(
          onTap: onTap,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 6, 0),
            child: Row(
              children: [
                _Avatar(id: id, size: 22),
                const SizedBox(width: 8),
                Text(
                  s.displayName,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: expired ? scheme.error : scheme.onSurface,
                  ),
                ),
                const SizedBox(width: 4),
                if (selected)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    iconSize: 16,
                    tooltip: '退出该账号',
                    onPressed: onClose,
                    icon: const Icon(Icons.close),
                  )
                else
                  const SizedBox(width: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A coloured circle with the account's first initial, with a badge for a
/// running monitor or an expired session.
class _Avatar extends ConsumerWidget {
  const _Avatar({required this.id, required this.size});
  final String id;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final s = ref.watch(sessionControllerProvider(id));
    final name = s.displayName;
    final initial = name.isEmpty ? '?' : name.characters.first;
    final expired = s.phase == AuthPhase.expired;
    final running = ref.watch(monitorRunningOfProvider(id));
    final avatar = CircleAvatar(
      radius: size / 2,
      backgroundColor: expired
          ? scheme.errorContainer
          : scheme.primaryContainer,
      child: Text(
        initial,
        style: TextStyle(
          fontSize: size * 0.42,
          fontWeight: FontWeight.w700,
          color: expired ? scheme.onErrorContainer : scheme.onPrimaryContainer,
        ),
      ),
    );
    if (!running && !expired) return avatar;
    return Badge(
      smallSize: 10,
      backgroundColor: expired ? scheme.error : Colors.green,
      child: avatar,
    );
  }
}

class _MonitorIcon extends ConsumerWidget {
  const _MonitorIcon({required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeId = ref.watch(activeAccountIdProvider);
    final count = activeId == null ? 0 : ref.watch(watchCountProvider);
    final icon = Icon(selected ? Icons.radar : Icons.radar_outlined);
    if (count == 0) return icon;
    return Badge(label: Text('$count'), child: icon);
  }
}

/// The 落选课程提醒 popup: date, course, teacher, outcome per row.
class _UnsuccessfulDialog extends StatelessWidget {
  const _UnsuccessfulDialog({required this.rows});
  final List<UnsuccessfulEntry> rows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text('${rows.length} 门课程落选'),
      content: SizedBox(
        width: 520,
        child: ListView.separated(
          shrinkWrap: true,
          itemCount: rows.length,
          separatorBuilder: (_, __) => const Divider(),
          itemBuilder: (context, i) {
            final r = rows[i];
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.displayTitle,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (r.teacherName.isNotEmpty) r.teacherName,
                            if (r.time.length >= 10) r.time.substring(0, 10),
                          ].join('  '),
                          style: TextStyle(
                            fontSize: 12,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusPill(
                    label: r.reason.isEmpty ? '落选' : r.reason,
                    color: scheme.error,
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('知道了'),
        ),
      ],
    );
  }
}

/// The tab a tapped notification opens: 课表 0, 课程 1, 抢课 2, 成绩 3.
int notificationDestinationIndex(String? payload) => switch (payload) {
  'selected' => 1,
  'monitor' => 2,
  'grades' => 3,
  _ => 0,
};

/// Global quick-jump command palette (`Cmd/Ctrl + K`).
class _CommandPaletteDialog extends StatefulWidget {
  const _CommandPaletteDialog({
    required this.onSelectTab,
    required this.onPushPage,
    required this.onToggleTheme,
    required this.onSyncTimetable,
  });

  final void Function(int tab, {int? courseSubTab}) onSelectTab;
  final void Function(Widget page) onPushPage;
  final VoidCallback onToggleTheme;
  final VoidCallback onSyncTimetable;

  @override
  State<_CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<_CommandPaletteDialog> {
  final _ctrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = <({
      IconData icon,
      String title,
      String subtitle,
      String keywords,
      VoidCallback onTap,
    })>[
      (
        icon: Icons.calendar_today_outlined,
        title: '课表',
        subtitle: '查看本周课表、日视图与调课',
        keywords: 'kb kebiao timetable schedule 课表',
        onTap: () => widget.onSelectTab(0),
      ),
      (
        icon: Icons.sync_rounded,
        title: '立即同步课表',
        subtitle: '从教务系统拉取最新课表',
        keywords: 'sync refresh 同步 刷新 课表',
        onTap: widget.onSyncTimetable,
      ),
      (
        icon: Icons.search_rounded,
        title: '选课查询',
        subtitle: '浏览全校课程与教学班余量',
        keywords: 'xk xuanke courses 选课 查询 课程',
        onTap: () => widget.onSelectTab(1, courseSubTab: 0),
      ),
      (
        icon: Icons.checklist_rounded,
        title: '已选课程',
        subtitle: '查看当前轮次已选列表与预览表',
        keywords: 'selected yixuan 已选 退课',
        onTap: () => widget.onSelectTab(1, courseSubTab: 1),
      ),
      (
        icon: Icons.dashboard_outlined,
        title: '选课概览',
        subtitle: '查看轮次信息与选课通知',
        keywords: 'overview 概览 轮次 通知',
        onTap: () => widget.onSelectTab(1, courseSubTab: 2),
      ),
      (
        icon: Icons.radar_rounded,
        title: '抢课监控',
        subtitle: '管理监控队列与开选突击模式',
        keywords: 'monitor qiangke 监控 抢课 捡漏',
        onTap: () => widget.onSelectTab(2),
      ),
      (
        icon: Icons.assessment_outlined,
        title: '成绩与 GPA 模拟',
        subtitle: '查看历年成绩、均绩走势与目标反推',
        keywords: 'grades gpa chengji 成绩 绩点 均绩 模拟',
        onTap: () => widget.onSelectTab(3),
      ),
      (
        icon: Icons.school_outlined,
        title: '学业进度',
        subtitle: '培养方案学分完成度与缺口',
        keywords: 'degree xueye 学业 学业完成查询 培养方案 个人方案查询 学分 毕业',
        onTap: () => widget.onPushPage(const DegreePage()),
      ),
      (
        icon: Icons.apps_outlined,
        title: '校园服务',
        subtitle: '搜索一网通办服务',
        keywords: '服务大厅 校园 一网通办 ehall',
        onTap: () => widget.onPushPage(const CampusServicesPage()),
      ),
      (
        icon: Icons.meeting_room_outlined,
        title: '空闲教室',
        subtitle: '按课表智能推荐附近连空自习教室',
        keywords: 'rooms kongjiaoshi 空教室 自习',
        onTap: () => widget.onPushPage(const FreeRoomsPage()),
      ),
      (
        icon: Icons.local_library_outlined,
        title: '图书馆预约',
        subtitle: '可视化平面图选座、研讨室预约与入馆码',
        keywords: 'library tushuguan 图书馆 选座 研讨室 入馆码',
        onTap: () => widget.onPushPage(const LibraryPage()),
      ),
      (
        icon: Icons.mark_email_unread_outlined,
        title: '校园消息',
        subtitle: '一网通办未读消息、待办与通知公告',
        keywords: 'inbox portal xiaoxi 消息 通知 待办',
        onTap: () => widget.onPushPage(const PortalInboxPage()),
      ),
      (
        icon: Icons.contrast_rounded,
        title: '切换深浅色主题',
        subtitle: '在浅色与深色外观间快速切换',
        keywords: 'theme dark light 主题 深色 浅色 夜间',
        onTap: widget.onToggleTheme,
      ),
      (
        icon: Icons.settings_outlined,
        title: '设置',
        subtitle: '账号安全、提醒、外观缩放与校外 VPN',
        keywords: 'settings shezhi 设置 vpn 缩放 提醒',
        onTap: () => widget.onPushPage(const SettingsScreen()),
      ),
    ];

    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? items
        : items
              .where(
                (i) =>
                    i.title.toLowerCase().contains(q) ||
                    i.subtitle.toLowerCase().contains(q) ||
                    i.keywords.toLowerCase().contains(q),
              )
              .toList();

    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480, maxHeight: 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: TextField(
                controller: _ctrl,
                autofocus: true,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.bolt_rounded),
                  hintText: '输入功能名快速直达（如：图书馆、空教室、成绩）',
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _ctrl.clear();
                            setState(() => _query = '');
                          },
                        ),
                ),
                onChanged: (v) => setState(() => _query = v),
                onSubmitted: (_) {
                  if (filtered.isNotEmpty) filtered.first.onTap();
                },
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: filtered.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        '没有匹配的功能',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      itemBuilder: (context, i) {
                        final item = filtered[i];
                        return ListTile(
                          leading: Icon(item.icon, color: scheme.primary),
                          title: Text(item.title),
                          subtitle: Text(item.subtitle),
                          onTap: item.onTap,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
