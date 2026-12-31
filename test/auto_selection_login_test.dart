import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/app/auto_selection_login.dart';
import 'package:nwafu_bksxk/app/edu_providers.dart';
import 'package:nwafu_bksxk/app/providers.dart';
import 'package:nwafu_bksxk/app/update_providers.dart';
import 'package:nwafu_bksxk/core/constants.dart';
import 'package:nwafu_bksxk/core/errors.dart';
import 'package:nwafu_bksxk/data/api_client.dart';
import 'package:nwafu_bksxk/data/auth_service.dart';
import 'package:nwafu_bksxk/data/captcha.dart';
import 'package:nwafu_bksxk/data/models.dart';
import 'package:nwafu_bksxk/ui/diagnostics_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/edu_fixtures.dart';

class _Auth extends AuthService {
  _Auth() : super(ApiClient(origin: 'https://example.invalid'));
  int requests = 0;
  @override
  Future<CaptchaChallenge> fetchCaptcha() async =>
      CaptchaChallenge(vtoken: 'v${++requests}', imageBytes: const []);
}

/// Answers each login with the next outcome: null = success, a string =
/// LoginException code, an AppError = thrown as is.
class _Session extends SessionController {
  _Session(super.ref, super.accountId, this.outcomes);
  final List<Object?> outcomes;
  final logins = <({String name, String password, String vtoken})>[];
  bool loggedOut = false;

  @override
  Future<void> login({
    required String loginName,
    required String password,
    required String verifyCode,
    required String vtoken,
    bool remember = true,
  }) async {
    logins.add((name: loginName, password: password, vtoken: vtoken));
    final o = outcomes.isEmpty ? null : outcomes.removeAt(0);
    if (o is String) throw LoginException(o, '模拟失败');
    if (o is AppError) throw o;
  }

  @override
  Future<void> logout() async => loggedOut = true;
}

Future<
  ({
    ProviderContainer c,
    _Auth auth,
    MemoryEduStorage storage,
    Map<String, _Session> sessions,
  })
>
setup({
  List<Object?> outcomes = const [],
  String? password = 'secret',
  bool passkey = false,
  Future<String?> Function(List<int>)? ocr,
  EduProtocol? protocol,
  List<Override> overrides = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  final storage = MemoryEduStorage(await SharedPreferences.getInstance());
  await storage.setEduAccount(
    EduAccount(username: '2024012001', usePasskey: passkey).encode(),
  );
  if (password != null) storage.passwords['2024012001'] = password;
  final auth = _Auth();
  final sessions = <String, _Session>{};
  final c = ProviderContainer(
    overrides: [
      storageProvider.overrideWithValue(storage),
      anonymousAuthProvider.overrideWithValue(
        protocol == null
            ? auth
            : AuthService(
                ApiClient(
                  origin: Env.defaultOrigin,
                  dio: Dio()..httpClientAdapter = protocol,
                ),
              ),
      ),
      ...overrides,
      captchaSolverProvider.overrideWithValue(
        OcrCaptchaSolver(ocr ?? (_) async => 'ab12'),
      ),
      sessionControllerProvider.overrideWith(
        (ref, id) => sessions[id] = _Session(ref, id, [...outcomes]),
      ),
      autoSelectionLoginProvider.overrideWith(
        (ref) => AutoSelectionLogin(ref, pause: Duration.zero),
      ),
    ],
  );
  addTearDown(c.dispose);
  return (c: c, auth: auth, storage: storage, sessions: sessions);
}

void main() {
  test('signs in with the unified password and shows the account', () async {
    final s = await setup();
    final ok = await s.c.read(autoSelectionLoginProvider.notifier).ensure();
    expect(ok, isTrue);
    final session = s.sessions['2024012001']!;
    expect(session.logins.single.password, 'secret');
    expect(s.c.read(signedInAccountsProvider), ['2024012001']);
    expect(s.c.read(activeAccountIdProvider), '2024012001');
    // Once per identity: a second call does nothing.
    expect(
      await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
      isFalse,
    );
    expect(s.auth.requests, 1);
  });

  test('misread captchas use at most the small budget', () async {
    final s = await setup(outcomes: List.filled(10, '3'));
    final auto = s.c.read(autoSelectionLoginProvider.notifier);
    expect(await auto.ensure(), isFalse);
    expect(s.auth.requests, AutoSelectionLogin.maxCaptchas);
    final state = s.c.read(autoSelectionLoginProvider);
    expect(state.phase, AutoSelectionPhase.failed);
    expect(state.message, contains('验证码'));
    expect(s.c.read(signedInAccountsProvider), isEmpty);
    // Not retried on its own; only when the user asks again.
    expect(await auto.ensure(), isFalse);
    expect(s.auth.requests, AutoSelectionLogin.maxCaptchas);
    await auto.ensure(force: true);
    expect(s.auth.requests, AutoSelectionLogin.maxCaptchas * 2);
  });

  test('unreadable captchas count against the budget too', () async {
    final s = await setup(ocr: (_) async => null);
    expect(
      await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
      isFalse,
    );
    expect(s.auth.requests, AutoSelectionLogin.maxCaptchas);
    expect(s.sessions['2024012001']?.logins ?? const [], isEmpty);
  });

  test(
    'one automatic run per app session, even after an identity change',
    () async {
      final s = await setup(outcomes: List.filled(10, '3'));
      final auto = s.c.read(autoSelectionLoginProvider.notifier);
      await auto.ensure();
      expect(s.auth.requests, AutoSelectionLogin.maxCaptchas);
      // The identity signs in again (same or another student): no new run.
      auto.forget();
      expect(await auto.ensure(), isFalse);
      expect(s.auth.requests, AutoSelectionLogin.maxCaptchas);
    },
  );

  test('concurrent calls collapse into one run', () async {
    final s = await setup(outcomes: List.filled(10, '3'));
    final auto = s.c.read(autoSelectionLoginProvider.notifier);
    await Future.wait([auto.ensure(), auto.ensure(), auto.ensure(force: true)]);
    expect(s.auth.requests, AutoSelectionLogin.maxCaptchas);
  });

  test('never starts while another login is in flight', () async {
    final s = await setup();
    final session = s.c.read(sessionControllerProvider('2024012001').notifier);
    session.state = session.state.copyWith(phase: AuthPhase.loggingIn);
    final auto = s.c.read(autoSelectionLoginProvider.notifier);
    expect(await auto.ensure(), isFalse);
    expect(await auto.ensure(force: true), isFalse);
    expect(s.auth.requests, 0);
  });

  test('a rejected password stops at once', () async {
    final s = await setup(outcomes: ['2']);
    await s.c.read(autoSelectionLoginProvider.notifier).ensure();
    expect(s.auth.requests, 1);
    expect(s.c.read(autoSelectionLoginProvider).message, contains('密码'));
  });

  const token = '/xsxkapp${Api.vcodeToken}';
  const image = '/xsxkapp${Api.vcodeImage}';
  const batch = '/xsxkapp${Api.batch}';
  const healthy = {'code': '1', 'dataList': []};

  test(
    'XHR interruption recovers only after the public endpoint responds',
    () async {
      final protocol = EduProtocol()
        ..add(
          'GET',
          token,
          (request) => throw DioException.connectionError(
            requestOptions: request,
            reason: 'The XMLHttpRequest onError callback was called.',
          ),
        )
        ..reply('GET', batch, healthy)
        ..reply('GET', token, {
          'code': '1',
          'data': {'token': 'fresh'},
        })
        ..reply('GET', image, 'image');
      final s = await setup(protocol: protocol);
      expect(
        await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
        isTrue,
      );
      expect(s.sessions['2024012001']!.logins.single.vtoken, 'fresh');
    },
  );
  Never interrupted(RequestOptions _) =>
      throw const HttpException('Connection closed before full header');

  test(
    'public probe recovers one interrupted captcha, never replays login',
    () async {
      final protocol = EduProtocol()
        ..add('GET', token, interrupted)
        ..reply('GET', batch, healthy)
        ..reply('GET', token, {
          'code': '1',
          'data': {'token': 'fresh'},
        })
        ..reply('GET', image, 'image');
      final s = await setup(protocol: protocol);
      expect(
        await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
        isTrue,
      );
      expect(s.sessions['2024012001']!.logins.single.vtoken, 'fresh');
      expect(protocol.requests, hasLength(4));
    },
  );

  test(
    'persistent captcha failure is distinct from a healthy public API',
    () async {
      final protocol = EduProtocol()
        ..add('GET', token, interrupted)
        ..reply('GET', batch, healthy)
        ..add('GET', token, interrupted);
      final s = await setup(protocol: protocol);
      final auto = s.c.read(autoSelectionLoginProvider.notifier);
      expect(await auto.ensure(), isFalse);
      final failure = s.c.read(autoSelectionLoginProvider);
      expect(failure.message, contains('验证码'));
      expect(failure.message, contains('公开接口可达'));
      expect(s.sessions['2024012001']!.logins, isEmpty);
      expect(await auto.ensure(), isFalse);
      expect(protocol.requests, hasLength(3));
      protocol
        ..reply('GET', token, {
          'code': '1',
          'data': {'token': 'manual'},
        })
        ..reply('GET', image, 'image');
      expect(await auto.ensure(force: true), isTrue);
      expect(s.c.read(autoSelectionLoginProvider).failureDiagnostic, isNull);
    },
  );

  test(
    'unreachable public API stops immediately and suggests campus access',
    () async {
      final protocol = EduProtocol()
        ..add('GET', token, interrupted)
        ..add('GET', batch, interrupted);
      final s = await setup(protocol: protocol);
      expect(
        await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
        isFalse,
      );
      expect(s.c.read(autoSelectionLoginProvider).message, contains('校园网'));
      expect(protocol.requests, hasLength(2));
    },
  );

  test('an HTML redirect is not proof of public connectivity', () async {
    final protocol = EduProtocol()..reply('GET', batch, '<html>login</html>');
    final client = ApiClient(
      origin: Env.defaultOrigin,
      dio: Dio()..httpClientAdapter = protocol,
    );
    final probe = await client.probe();
    expect(probe.reachable, isFalse);
    expect(probe.error?.kind, AppErrorKind.schemaOrRedirect);
  });

  test(
    'a rate limit or local processing error never causes another fetch',
    () async {
      for (final throttle in [true, false]) {
        final protocol = EduProtocol();
        if (throttle) {
          protocol.reply('GET', token, 'Not allowed to visit this website');
        } else {
          protocol.add('GET', token, (_) => throw StateError('cookie failure'));
        }
        final s = await setup(protocol: protocol);
        expect(
          await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
          isFalse,
        );
        expect(protocol.requests, hasLength(1));
        final message = s.c.read(autoSelectionLoginProvider).message;
        expect(message, isNot(contains('校园网')));
        if (throttle) expect(message, contains('频繁'));
      }
    },
  );

  test(
    'profile timeout does not resubmit credentials or reveal the ID',
    () async {
      final error = AppError.fromDio(
        DioException(
          requestOptions: RequestOptions(path: Api.studentInfo('2024012001')),
          type: DioExceptionType.receiveTimeout,
        ),
      );
      final protocol = EduProtocol()
        ..reply('GET', token, {
          'code': '1',
          'data': {'token': 'fresh'},
        })
        ..reply('GET', image, 'image')
        ..reply('GET', batch, healthy);
      final s = await setup(protocol: protocol, outcomes: [error]);
      expect(
        await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
        isFalse,
      );
      expect(s.sessions['2024012001']!.logins, hasLength(1));
      final state = s.c.read(autoSelectionLoginProvider);
      expect(state.message, contains('学生选课信息'));
      expect(state.message, contains('超时'));
      expect(state.failureDiagnostic, 'profile/timeout/receiveTimeout');
    },
  );

  test('TLS failures never trigger another captcha request', () async {
    final protocol = EduProtocol()
      ..add('GET', token, (_) => throw const HandshakeException());
    final s = await setup(protocol: protocol);
    expect(
      await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
      isFalse,
    );
    expect(s.c.read(autoSelectionLoginProvider).message, contains('证书'));
    expect(protocol.requests, hasLength(1));
  });

  testWidgets('diagnosis keeps public success separate from login failure and '
      'never copies credentials', (tester) async {
    final error = AppError.fromDio(
      DioException.connectionError(
        requestOptions: RequestOptions(
          path: '${Env.defaultOrigin}/xsxkapp${Api.checkLogin}',
          queryParameters: {'loginPwd': 'secret', 'vtoken': 'sensitive'},
        ),
        reason: 'sensitive',
      ),
    );
    final protocol = EduProtocol()
      ..reply('GET', token, {
        'code': '1',
        'data': {'token': 'sensitive'},
      })
      ..reply('GET', image, 'image')
      ..reply('GET', batch, healthy);
    final s = await setup(
      protocol: protocol,
      outcomes: [error],
      overrides: [
        reachabilityProvider.overrideWith(
          (_) async => ReachabilityResult(reachable: true, detail: '可达'),
        ),
        onlineUsersProvider.overrideWith(
          (_) async => const OnlineUserStats(count: 203),
        ),
        appVersionProvider.overrideWith((_) async => '2.1.2'),
      ],
    );
    final auto = s.c.read(autoSelectionLoginProvider.notifier);
    expect(await tester.runAsync(() => auto.ensure()), isFalse);
    expect(s.sessions['2024012001']!.logins, hasLength(1));
    expect(s.c.read(autoSelectionLoginProvider).message, contains('提交登录'));
    String? report;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') report = call.arguments['text'];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: s.c,
        child: const MaterialApp(home: DiagnosticsPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('公开接口正常'), findsOneWidget);
    final copy = find.text('复制诊断信息');
    await tester.scrollUntilVisible(copy, 240);
    await tester.pumpAndSettle();
    await tester.tap(copy);
    await tester.pump();
    expect(report, contains('reachable: true'));
    expect(report, contains('online_users: 203'));
    expect(report, contains('auto_login_failure: login/'));
    expect(report, contains('connectionError'));
    expect(report, isNot(matches('secret|sensitive|2024012001|loginPwd')));
    await tester.pumpWidget(const SizedBox());
  });

  test('nothing happens without a saved password or with a passkey', () async {
    for (final s in [await setup(password: null), await setup(passkey: true)]) {
      expect(
        await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
        isFalse,
      );
      expect(s.auth.requests, 0);
      expect(
        s.c.read(autoSelectionLoginProvider).phase,
        AutoSelectionPhase.idle,
      );
    }
  });

  test('nothing happens when a selection account is already in', () async {
    final s = await setup();
    s.c.read(signedInAccountsProvider.notifier).state = ['other'];
    expect(
      await s.c.read(autoSelectionLoginProvider.notifier).ensure(),
      isFalse,
    );
    expect(s.auth.requests, 0);
  });

  test('identity logout signs out the same student only', () async {
    final s = await setup();
    await s.c.read(autoSelectionLoginProvider.notifier).ensure();
    // A second, unrelated selection account (multi-account tabs).
    s.c.read(sessionControllerProvider('other'));
    s.c.read(signedInAccountsProvider.notifier).state = [
      ...s.c.read(signedInAccountsProvider),
      'other',
    ];
    final mine = s.sessions['2024012001']!;
    await s.c.read(eduSessionProvider.notifier).logout();
    expect(mine.loggedOut, isTrue);
    expect(s.sessions['other']!.loggedOut, isFalse);
    expect(s.c.read(signedInAccountsProvider), ['other']);
  });
}
