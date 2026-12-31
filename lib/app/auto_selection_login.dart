/// 一次登录: the selection system (bksxk) takes the same student ID and
/// password as the unified identity, so when the identity is signed in with
/// a remembered password and no selection account is signed in, the shell
/// signs into bksxk on its own instead of showing the login form.
///
/// It goes through the normal captcha login (session-less captcha client,
/// on-device OCR, `SessionController.login`), with a small budget: the school
/// gateway blocks clients that fetch `vcode.do` too often, and the account is
/// frozen for logging in from too many clients. So it runs at most once per
/// app session, never while another login is in flight, and any failure
/// leaves the regular (prefilled) login form. Only the user's tap retries.
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants.dart';
import '../core/errors.dart';
import '../core/web_env.dart';
import '../data/auth_service.dart';
import 'edu_providers.dart';
import 'providers.dart';

enum AutoSelectionPhase {
  /// Nothing to do, or not tried yet.
  idle,
  running,

  /// Gave up; [AutoSelectionLoginState.message] says why.
  failed,
}

enum _LoginStep {
  captcha('获取验证码'),
  image('加载验证码图片'),
  ocr('识别验证码'),
  login('提交登录'),
  profile('读取学生选课信息'),
  batches('读取选课轮次');

  const _LoginStep(this.label);
  final String label;

  // Only classify paths. Never retain the URL, student number or query.
  _LoginStep forRequest(DioException? error) {
    final path = error?.requestOptions.path;
    if (path == null) return this;
    if (path.endsWith(Api.vcodeImage)) return image;
    if (path.endsWith(Api.vcodeToken)) return captcha;
    if (path.endsWith(Api.checkLogin)) return login;
    if (path.endsWith(Api.batch)) return batches;
    if (path.contains('/xsxkapp/student/')) return profile;
    return this;
  }
}

class AutoSelectionLoginState {
  const AutoSelectionLoginState({
    this.phase = AutoSelectionPhase.idle,
    this.message = '',
    this.attempt = 0,
    this.failureDiagnostic,
  });
  final AutoSelectionPhase phase;
  final String message;
  final int attempt;

  /// Safe to copy: enum names only, never request data or server messages.
  final String? failureDiagnostic;
  bool get running => phase == AutoSelectionPhase.running;
}

class AutoSelectionLogin extends StateNotifier<AutoSelectionLoginState> {
  AutoSelectionLogin(
    this._ref, {
    this.pause = const Duration(milliseconds: 800),
  }) : super(const AutoSelectionLoginState());

  final Ref _ref;

  /// One automatic run per app session, whatever the identity: a failed
  /// run is never repeated on its own (the school freezes accounts that
  /// log in from too many clients). Only an explicit tap retries.
  bool _autoUsed = false;
  bool _busy = false;

  /// Captcha fetches per run (each one is a `vcode.do` request).
  static const maxCaptchas = 3;

  /// Pause between captcha fetches, to stay well under the gateway's limit.
  final Duration pause;

  /// The student ID that would be signed in, when the conditions hold:
  /// a password-signed-in identity and no selection account signed in.
  String? get candidate {
    final account = _ref.read(eduSessionProvider).account;
    if (account == null || account.usePasskey) return null;
    if (_ref.read(signedInAccountsProvider).isNotEmpty) return null;
    return account.username;
  }

  /// Whether the session controller for [id] is in the middle of a login
  /// started elsewhere (the login form, the re-login dialog).
  bool _loginInFlight(String id) =>
      _ref.read(sessionControllerProvider(id)).phase == AuthPhase.loggingIn;

  /// Signs in if the conditions hold. Without [force] this runs at most once
  /// per app session; [force] is for the user's own 再试一次. Never starts
  /// while another login is in flight. Returns true when a selection
  /// account was signed in.
  Future<bool> ensure({bool force = false}) async {
    final id = candidate;
    if (id == null || _busy || state.running) return false;
    if (needsSelectionBridgeUpdate &&
        _ref.read(storageProvider).origin() == Env.defaultOrigin) {
      return false;
    }
    if (!force && _autoUsed) return false;
    if (_loginInFlight(id)) return false;
    _busy = true;
    try {
      return await _run(id, consumeAutoBudget: !force);
    } finally {
      _busy = false;
    }
  }

  Future<bool> _run(String id, {required bool consumeAutoBudget}) async {
    final password = await _ref.read(storageProvider).eduPassword(id);
    if (!mounted) return false;
    if (password == null || password.isEmpty) {
      state = const AutoSelectionLoginState();
      return false;
    }
    if (consumeAutoBudget) _autoUsed = true;
    final edu = _ref.read(eduSessionProvider.notifier);
    final epoch = edu.epoch;
    bool stillWanted() =>
        mounted &&
        edu.isCurrent(epoch) &&
        _ref.read(signedInAccountsProvider).isEmpty &&
        !_loginInFlight(id);

    var misreads = 0;
    String? failure;
    String? diagnostic;
    bool? publicReachable;
    for (var attempt = 1; attempt <= maxCaptchas; attempt++) {
      if (!stillWanted()) return _stop();
      state = AutoSelectionLoginState(
        phase: AutoSelectionPhase.running,
        attempt: attempt,
      );
      if (attempt > 1) {
        await Future<void>.delayed(pause);
        if (!stillWanted()) return _stop();
      }
      var step = _LoginStep.captcha;
      final auth = _ref.read(anonymousAuthProvider);
      try {
        final challenge = await auth.fetchCaptcha();
        if (!stillWanted()) return _stop();
        step = _LoginStep.ocr;
        final code = await _ref
            .read(captchaSolverProvider)
            .solve(challenge.imageBytes);
        if (code == null || code.isEmpty) {
          misreads++;
          continue;
        }
        if (!stillWanted()) return _stop();
        step = _LoginStep.login;
        final wasSaved = _ref
            .read(storageProvider)
            .accounts()
            .any((a) => a.id == id);
        await _ref
            .read(sessionControllerProvider(id).notifier)
            .login(
              loginName: id,
              password: password,
              verifyCode: code,
              vtoken: challenge.vtoken,
            );
        if (!stillWanted()) {
          // The identity changed while logging in; do not keep its session
          // or newly persisted selection credentials.
          if (mounted) {
            await leaveAccountFrom(_ref, id);
            if (!wasSaved) {
              await _ref.read(storageProvider).removeAccount(id);
            }
          }
          return _stop();
        }
        _ref.read(accountsProvider.notifier).refresh();
        enterAccountFrom(_ref, id);
        state = const AutoSelectionLoginState();
        return true;
      } on LoginException catch (e) {
        if (e.code == '3') {
          misreads++;
          continue;
        }
        diagnostic = '${step.name}/rejected';
        failure = e.code == '2' ? '选课系统没接受统一身份认证的密码，请手动登录' : e.message;
        break;
      } on AppError catch (e) {
        if (!stillWanted()) return _stop();
        final raw = e.raw;
        final dio = raw is DioException ? raw : null;
        final failed = step.forRequest(dio);
        final connection =
            e.kind == AppErrorKind.campusNetwork ||
            e.kind == AppErrorKind.timeout;
        // XHR reports bridge interruptions and CORS blocks identically.
        // Require a successful public request before retrying either.
        final canProbe =
            e.retryable ||
            (isWebRuntime && dio?.type == DioExceptionType.connectionError);
        if (connection && canProbe && publicReachable == null) {
          publicReachable = (await auth.probe()).reachable;
          if (!stillWanted()) return _stop();
          // One recovery within the existing budget. A lost login response
          // does not mean the server rejected it: never replay credentials.
          if (publicReachable &&
              step == _LoginStep.captcha &&
              attempt < maxCaptchas) {
            continue;
          }
        }
        final status = dio?.response?.statusCode;
        diagnostic =
            '${failed.name}/${e.kind.name}'
            '${dio == null ? '' : '/${dio.type.name}'}'
            '${status == null ? '' : '/$status'}';
        if (connection && publicReachable == true) {
          final reason = e.kind == AppErrorKind.timeout ? '连接超时' : '连接中断';
          failure = '${failed.label}时$reason。公开接口可达，请稍后重试。';
        } else {
          final hint =
              e.hint ??
              (e.kind == AppErrorKind.campusNetwork ? '请检查校园网或校外访问连接。' : null);
          failure = '${failed.label}失败：${e.message}';
          if (hint != null) failure = '$failure。$hint';
        }
        break;
      } catch (_) {
        diagnostic = '${step.name}/unknown';
        failure = '${step.label}失败，请稍后重试';
        break;
      }
    }
    if (!stillWanted()) return _stop();
    state = AutoSelectionLoginState(
      phase: AutoSelectionPhase.failed,
      message: failure ?? '验证码自动识别 $misreads 次没通过，请手动登录',
      failureDiagnostic: diagnostic ?? 'captcha/misread',
    );
    return false;
  }

  bool _stop() {
    if (mounted) state = const AutoSelectionLoginState();
    return false;
  }

  /// Clears a failure message (e.g. after the identity changed). Does not
  /// re-arm the once-per-session automatic run.
  void forget() {
    if (mounted && !state.running) state = const AutoSelectionLoginState();
  }
}

final autoSelectionLoginProvider =
    StateNotifierProvider<AutoSelectionLogin, AutoSelectionLoginState>((ref) {
      final auto = AutoSelectionLogin(ref);
      // A new identity clears an old failure message; the automatic run
      // itself stays spent for this session.
      ref.listen<String?>(
        eduSessionProvider.select((s) => s.account?.username),
        (_, _) => auto.forget(),
      );
      return auto;
    });
