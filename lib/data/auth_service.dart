/// Authentication + session lifecycle.
///
/// Login sequence (transcribed from the site's index.min.js):
///   1. GET student/4/vcode.do            -> data.token = vtoken
///   2. GET student/vcode/image.do?vtoken -> captcha image bytes
///   3. loginPwd = base64(strEnc(pw, this,password,is))
///   4. GET student/check/login.do?timestrap=<ms> with
///      loginName, loginPwd, verifyCode, vtoken
///      -> code=="1": data.token (auth), data.number (studentCode)
///   5. GET student/<studentCode>.do      -> student profile
///   6. GET elective/batch.do             -> supplementary public metadata
///
/// [SessionManager] holds the live token and knows how to silently re-login,
/// which the [ApiClient] invokes when it detects an expired session. Because a
/// text captcha is required, silent re-login needs a captcha solver; the manager
/// delegates that to a pluggable [CaptchaSolver].
library;

import 'dart:typed_data';

import '../core/constants.dart';
import '../core/crypto/des_login.dart';
import '../core/errors.dart';
import 'api_client.dart';
import 'captcha.dart';
import 'info_service.dart';
import 'models.dart';
import 'param_builders.dart';

/// A single captcha challenge: the token to submit with, and the image bytes.
class CaptchaChallenge {
  CaptchaChallenge({required this.vtoken, required List<int> imageBytes})
      : imageBytes = imageBytes is Uint8List
            ? imageBytes
            : Uint8List.fromList(imageBytes);
  final String vtoken;
  final Uint8List imageBytes;
}

/// Outcome of a login attempt.
class LoginResult {
  LoginResult({required this.token, required this.studentCode});
  final String token;
  final String studentCode;
}

/// Raised when the server rejects credentials or the captcha.
class LoginException implements Exception {
  LoginException(this.code, this.message);

  /// Server code: "2" bad credentials, "3" bad captcha, others map to messages.
  final String code;
  final String message;
  @override
  String toString() => 'LoginException($code): $message';
}

/// Full post-login context, retaining the public `batch.do` rows so callers
/// can detect frozen/historical student round snapshots.
class ContextLoadResult {
  const ContextLoadResult({
    required this.student,
    required this.batches,
    required this.publicBatches,
  });

  final StudentInfo student;
  final List<ElectiveBatch> batches;
  final List<ElectiveBatch> publicBatches;
}

class AuthService {
  AuthService(this._client);

  final ApiClient _client;

  /// Public control request on the captcha transport, without spending a
  /// challenge or attempting another login.
  Future<ReachabilityResult> probe() => _client.probe();

  /// Step 1+2: fetch a fresh captcha token and its image.
  Future<CaptchaChallenge> fetchCaptcha() async {
    // Warm/pin a verified-fresh cluster node before fetching the captcha so
    // vcode.do, check/login.do, and student/<code>.do avoid stale backend nodes.
    await _client.pinFreshNode();
    final tokenRes =
        await _client.getJson(Api.vcodeToken, auth: false, allowRelogin: false);
    if (!tokenRes.ok) {
      final body = tokenRes.data is String ? tokenRes.data as String : '';
      if (body.contains('Not allowed to visit') || body.contains('禁止访问')) {
        throw AppError(
          AppErrorKind.maintenanceOrThrottle,
          message: '获取验证码过于频繁，网关暂时限制访问',
          hint: '请稍等片刻再刷新验证码，不要连续快速点击。',
          retryable: false,
        );
      }
      if (tokenRes.msg == 'non-json' || tokenRes.msg == 'empty') {
        throw AppError(
          AppErrorKind.schemaOrRedirect,
          message: '验证码接口返回异常内容',
          hint: '请确认校园网连接正常后重试。',
        );
      }
      throw AppError.fromBusiness(
        tokenRes.code,
        tokenRes.msg.isEmpty ? '获取验证码令牌失败' : tokenRes.msg,
      );
    }
    final vtoken = _extractToken(tokenRes);
    if (vtoken.isEmpty) {
      throw LoginException('0', '获取验证码令牌失败');
    }
    final bytes = await _client.getBytes(Api.vcodeImage,
        query: {'vtoken': vtoken}, auth: false);
    return CaptchaChallenge(vtoken: vtoken, imageBytes: bytes);
  }

  String _extractToken(ApiResult res) {
    final data = res.data;
    if (data is Map && data['token'] != null) {
      return data['token'].toString().trim();
    }
    // Some deployments put it directly in a short data string; never accept HTML.
    if (data is String) {
      final s = data.trim();
      if (s.isNotEmpty && !s.contains('<') && s.length < 256) return s;
    }
    return '';
  }

  /// Steps 3+4: submit credentials with a solved captcha. On success the token
  /// is installed into the client. Does NOT fetch profile/batches — call
  /// [loadContext] after.
  Future<LoginResult> login({
    required String loginName,
    required String password,
    required String verifyCode,
    required String vtoken,
  }) async {
    // Clear any stale cookies from a prior expired session, then immediately
    // pin a verified-fresh load-balancer `route` cookie so login never lands on
    // a zombie backend node serving frozen historical rounds.
    await _client.clearCookies();
    await _client.pinFreshNode();
    final loginPwd = encodeLoginPassword(password);
    final res = await _client.getJson(
      Api.checkLogin,
      auth: false,
      addTimestamp: false,
      allowRelogin: false,
      query: {
        'timestrap': ApiClient.nowStamp(),
        'loginName': loginName,
        'loginPwd': loginPwd,
        'verifyCode': verifyCode,
        'vtoken': vtoken,
      },
    );

    final code = res.code;
    if (code == '1') {
      final data = res.data;
      final token = (data is Map ? data['token'] : null)?.toString() ?? '';
      final number = (data is Map ? data['number'] : null)?.toString() ?? '';
      if (token.isEmpty) throw LoginException('0', '登录响应缺少 token');
      _client.token = token;
      return LoginResult(token: token, studentCode: number);
    }
    // Map the frontend's known codes to messages.
    switch (code) {
      case '2':
        throw LoginException('2', '登录名或密码不正确');
      case '3':
        throw LoginException('3', '验证码不正确');
      default:
        if (res.msg == 'non-json' || res.msg == 'empty') {
          throw AppError(
            AppErrorKind.schemaOrRedirect,
            message: '选课服务器返回异常页面，请稍后重试',
            hint: '请确认校园网连接正常；若刚刷过验证码请稍等片刻。',
          );
        }
        throw LoginException(code, res.msg.isEmpty ? '登录失败' : res.msg);
    }
  }

  /// The student profile owns round membership; public rows only enrich it.
  Future<(StudentInfo, List<ElectiveBatch>)> loadContext(
      String studentCode) async {
    final detailed = await loadContextDetailed(studentCode);
    return (detailed.student, detailed.batches);
  }

  /// Same as [loadContext], also exposing the public `batch.do` rows so login
  /// and refresh flows can detect stale historical snapshots.
  Future<ContextLoadResult> loadContextDetailed(
    String studentCode, {
    bool allowRelogin = true,
  }) async {
    final infoRes = await _client.getJson(
      Api.studentInfo(studentCode),
      allowRelogin: allowRelogin,
    );
    if (!infoRes.ok) {
      throw AppError.fromBusiness(
          infoRes.code, infoRes.msg.isEmpty ? '获取学生选课信息失败' : infoRes.msg);
    }
    if (infoRes.data is! Map) {
      throw AppError(AppErrorKind.schemaOrRedirect,
          message: '学生选课信息格式异常', hint: '未读取公共轮次作为替代，请稍后重试。');
    }
    final infoMap = (infoRes.data as Map).cast<String, dynamic>();
    final regular = infoMap['electiveBatchList'];
    final experimental = infoMap['expElectiveBatchList'];
    if ((regular is! List && experimental is! List) ||
        (regular != null && regular is! List) ||
        (experimental != null && experimental is! List)) {
      throw AppError(AppErrorKind.schemaOrRedirect,
          message: '学生接口未返回有效的选课轮次列表', hint: '不能用公共轮次代替学生轮次，请稍后重试。');
    }
    final info = StudentInfo.fromJson(infoMap);
    final batchRes = await _client.getJson(Api.batch, allowRelogin: allowRelogin);
    final publicRows = batchRes.dataList
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    final batches = mergeBatchAvailability(publicRows, infoMap);
    final publicBatches = publicRows.map(ElectiveBatch.fromJson).toList();
    return ContextLoadResult(
      student: info,
      batches: batches,
      publicBatches: publicBatches,
    );
  }

  /// Confirms whether a batch is currently open (called before write ops).
  Future<bool> isBatchOpen(String batchCode) async {
    final res = await _client.postForm(Api.batchIsOpen, {'xklcdm': batchCode});
    // Server returns code=1, msg=1 when open.
    return res.ok && (res.msg == '1' || res.msg.isEmpty);
  }

  /// Confirms that the student acknowledged the selected round's notice
  /// (student/xklcqr.do), matching the official post-login flow.
  Future<ApiResult> confirmBatch({
    required String studentCode,
    required String batchCode,
  }) =>
      _client.postForm(
        Api.batchConfirm,
        buildBatchConfirmParam(
          studentCode: studentCode,
          electiveBatchCode: batchCode,
        ),
      );

  /// Logs out on the server (logout.do). Best-effort: the caller clears the
  /// local session regardless of the outcome, since the cookie/token are gone
  /// either way. Official indexBS.min.js sends the `token` header so the server
  /// actually invalidates the session instead of redirecting to index.do.
  Future<void> logout(String studentCode) async {
    try {
      await _client.getJson(
        Api.logout,
        auth: true,
        addTimestamp: false,
        allowRelogin: false,
        query: buildLogoutQuery(
          studentCode: studentCode,
          timestamp: ApiClient.nowStamp(),
        ),
      );
    } catch (_) {
      // Swallow: the local session is dropped below regardless.
    }
    _client.token = null;
    await _client.clearCookies();
  }
}

/// The official post-login picker uses only the student profile's regular and
/// experimental lists. batch.do may describe other/old rounds: it must never
/// add membership or override student eligibility/acknowledgement state.
List<ElectiveBatch> mergeBatchAvailability(
  List<Map<String, dynamic>> batchRows,
  Map<String, dynamic> studentInfo,
) {
  String codeOf(Map<String, dynamic> m) =>
      (m['electiveBatchCode'] ?? m['code'] ?? m['xklcdm'] ?? '').toString();
  List<Map<String, dynamic>> rows(dynamic v) => v is List
      ? v.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
      : const [];

  final profileRows = [
    ...rows(studentInfo['electiveBatchList']),
    ...rows(studentInfo['expElectiveBatchList']),
  ];
  final byCode = {for (final r in batchRows) codeOf(r): r};
  const studentFields = {
    'canSelect',
    'noSelectReason',
    'needConfirm',
    'isConfirmed',
  };
  final merged = <ElectiveBatch>[];
  final seen = <String>{};
  for (final profile in profileRows) {
    final code = codeOf(profile);
    if (code.isEmpty || !seen.add(code)) continue;
    final public = byCode[code];
    merged.add(ElectiveBatch.fromJson({
      if (public != null)
        for (final entry in public.entries)
          if (!studentFields.contains(entry.key) && entry.value != null)
            entry.key: entry.value,
      for (final entry in profile.entries)
        if (entry.value != null) entry.key: entry.value,
    }));
  }
  return merged;
}

/// Pure batch-selection policy used after login and unit-tested independently.
/// Prefer the first selectable round; if none are open, keep the first visible
/// round for read-only browsing while reporting [hasSelectable] = false so UI
/// can warn instead of implying the round is usable.
({ElectiveBatch? batch, bool hasSelectable}) selectInitialBatch(
    List<ElectiveBatch> list) {
  if (list.isEmpty) return (batch: null, hasSelectable: false);
  for (final b in list) {
    if (b.canSelect) return (batch: b, hasSelectable: true);
  }
  return (batch: list.first, hasSelectable: false);
}

DateTime? _parseServerDateTime(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final iso = s.replaceFirst(' ', 'T');
  // NWAFU timestamps have no timezone suffix and are always China Standard Time.
  final hasZone = iso.endsWith('Z') ||
      iso.endsWith('z') ||
      (iso.length > 10 &&
          (iso.substring(10).contains('+') || iso.substring(10).contains('-')));
  return DateTime.tryParse(hasZone ? iso : '$iso+08:00');
}

DateTime? _newestBatchTime(List<ElectiveBatch> list) {
  DateTime? newest;
  for (final b in list) {
    final t = _parseServerDateTime(b.endTime) ??
        _parseServerDateTime(b.beginTime);
    if (t != null && (newest == null || t.isAfter(newest))) {
      newest = t;
    }
  }
  return newest;
}

/// True when [now] falls inside the batch's advertised `[beginTime, endTime]`.
bool isBatchWindowActiveNow(ElectiveBatch batch, {DateTime? now}) {
  final start = _parseServerDateTime(batch.beginTime);
  final end = _parseServerDateTime(batch.endTime);
  if (start == null || end == null) return false;
  final cur = now ?? DateTime.now();
  return !cur.isBefore(start) && !cur.isAfter(end);
}

/// Detects when a post-login round list looks like a frozen/historical
/// snapshot (either from a lagging backend node in NWAFU's multi-node `bksxk`
/// cluster or from a cold first-login server cache) rather than the cluster's
/// current rounds.
bool looksLikeStaleRoundSnapshot({
  required List<ElectiveBatch> studentBatches,
  required List<ElectiveBatch> publicBatches,
  int? nodeInitTimestamp,
  int? knownClusterInitTimestamp,
}) {
  // 1. Definitive signal: this node's sysparam initTimestamp lags behind
  //    another node we already observed in the same cluster.
  if (nodeInitTimestamp != null &&
      knownClusterInitTimestamp != null &&
      nodeInitTimestamp < knownClusterInitTimestamp) {
    return true;
  }

  // 2. Cross-check regular student rounds against fresh public batch.do rows:
  //    if the student only received closed historical regular rounds that have
  //    ZERO overlap with the cluster's current batch.do and are strictly older
  //    than batch.do, the student snapshot is stale.
  final regularStudent =
      studentBatches.where((b) => b.batchType != '02').toList();
  final regularPublic =
      publicBatches.where((b) => b.batchType != '02').toList();
  if (regularStudent.isEmpty || regularPublic.isEmpty) return false;
  if (regularStudent.any((b) => b.canSelect)) return false;

  final studentCodes =
      regularStudent.map((b) => b.code).where((c) => c.isNotEmpty).toSet();
  final publicCodes =
      regularPublic.map((b) => b.code).where((c) => c.isNotEmpty).toSet();
  if (studentCodes.isEmpty || publicCodes.isEmpty) return false;
  if (studentCodes.intersection(publicCodes).isNotEmpty) return false;

  final studentNewest = _newestBatchTime(regularStudent);
  final publicNewest = _newestBatchTime(regularPublic);
  if (studentNewest != null && publicNewest != null) {
    return publicNewest.isAfter(studentNewest);
  }
  return true;
}

/// Owns the live session and performs silent, captcha-solving re-login.
///
/// When [ApiClient] sees an expired session, it calls [relogin], which replays
/// the full login using the stored password and a captcha solved by [solver].
/// If the solver cannot produce an answer (e.g. no OCR configured and the app is
/// backgrounded), re-login fails gracefully and the caller surfaces it.
class SessionManager {
  SessionManager({
    required this._client,
    required this._auth,
    required this._solver,
    this._info,
  }) {
    _client.onSessionExpired = _onExpired;
  }

  final ApiClient _client;
  final AuthService _auth;
  final InfoService? _info;
  CaptchaSolver _solver;

  String? _loginName;
  String? _password;

  /// Captcha attempts the silent re-login may spend before giving up.
  /// 0 disables silent re-login: the first expiry goes straight to the user;
  /// a negative value means unlimited (keeps trying with backoff).
  int maxSilentReloginAttempts = 3;

  /// Master switch for silent re-login. Off = every drop asks the user.
  bool silentReloginEnabled = true;

  /// Why the last silent re-login gave up, for the re-login dialog.
  String lastFailure = '';

  /// Fired when a silent re-login could not recover the session (attempts
  /// exhausted, no stored password, the account was rejected, or the session
  /// is [contested]). The UI prompts the user to log in again.
  void Function()? onSilentReloginFailed;

  /// The server keeps one session per account, so a login in a browser kills
  /// the app's session and vice versa. With [contestedGuardEnabled], if the
  /// app re-logged in silently and was kicked again within [contestedWindow],
  /// someone else is using the account and re-logging in again would only
  /// kick them in turn, every heartbeat. Off by default: the user asked for
  /// the app to win the session unless they turn this on.
  bool contestedGuardEnabled = false;
  Duration contestedWindow = const Duration(minutes: 3);
  DateTime? _lastSilentRelogin;

  /// True when the last expiry was left alone because the account is in use
  /// elsewhere (see [contestedWindow]). Cleared by the next login.
  bool contested = false;

  /// Fired after a silent re-login succeeded.
  void Function()? onSilentReloginSucceeded;

  StudentInfo? student;
  List<ElectiveBatch> batches = [];
  ElectiveBatch? activeBatch;

  ApiClient get client => _client;
  AuthService get auth => _auth;
  String? get studentCode => student?.studentCode;

  set solver(CaptchaSolver s) => _solver = s;

  /// Remembers credentials so silent re-login can replay them.
  void rememberCredentials(String loginName, String password) {
    _loginName = loginName;
    _password = password;
    contested = false;
    _lastSilentRelogin = null;
  }

  /// Clears in-memory credentials so any in-flight silent re-login halts
  /// immediately on explicit logout.
  void clearCredentials() {
    _loginName = null;
    _password = null;
    contested = false;
    _lastSilentRelogin = null;
  }

  /// Full interactive login: caller supplies the solved captcha. Loads context
  /// and remembers credentials for later silent re-login.
  Future<void> loginInteractive({
    required String loginName,
    required String password,
    required String verifyCode,
    required String vtoken,
  }) async {
    final res = await _auth.login(
      loginName: loginName,
      password: password,
      verifyCode: verifyCode,
      vtoken: vtoken,
    );
    // A rejection of a brand-new session is not an idle expiry. Do not
    // silently resubmit credentials before the first profile has loaded.
    var loaded = await _auth.loadContextDetailed(
      res.studentCode,
      allowRelogin: false,
    );
    rememberCredentials(loginName, password);
    var nodeTs = await _client.fetchCurrentNodeInitTimestamp();
    var stale = looksLikeStaleRoundSnapshot(
      studentBatches: loaded.batches,
      publicBatches: loaded.publicBatches,
      nodeInitTimestamp: nodeTs,
      knownClusterInitTimestamp: _client.knownClusterInitTimestamp,
    );

    // Recovery 1: if this node lags behind the cluster (e.g., a frozen zombie
    // backend node serving old rounds), rotate to a verified-fresh node and
    // reload the context.
    if (stale) {
      await _client.pinFreshNode(forceRefresh: true);
      try {
        final refreshed = await _auth.loadContextDetailed(res.studentCode);
        loaded = refreshed;
        nodeTs = await _client.fetchCurrentNodeInitTimestamp();
        stale = looksLikeStaleRoundSnapshot(
          studentBatches: loaded.batches,
          publicBatches: loaded.publicBatches,
          nodeInitTimestamp: nodeTs,
          knownClusterInitTimestamp: _client.knownClusterInitTimestamp,
        );
      } catch (_) {
        // Fall through to Recovery 2 if the fresh node rejected the session.
      }
    }

    // Recovery 2: if the student profile STILL returned a stale/historical
    // round snapshot on first login (even on a verified-fresh node), perform
    // one transparent silent re-login and reload the context so the user never
    // has to manually log out and log back in.
    if (stale) {
      final previousFailure = lastFailure;
      final freshToken = await _silentRelogin(maxAttemptsOverride: 2);
      lastFailure = previousFailure;
      if (freshToken != null) {
        try {
          loaded = await _auth.loadContextDetailed(res.studentCode);
        } catch (_) {
          // Keep the earlier response if reload fails.
        }
      }
    }

    var info = loaded.student;
    var batchList = loaded.batches;
    var initialChoice = selectInitialBatch(batchList);

    // Recovery 3: if a round's advertised window is open right now yet came
    // back closed on cold login, give the fresh session one short retry.
    if (!stale &&
        !initialChoice.hasSelectable &&
        batchList.any(isBatchWindowActiveNow)) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      try {
        final retry = await _auth.loadContextDetailed(res.studentCode);
        info = retry.student;
        batchList = retry.batches;
        initialChoice = selectInitialBatch(batchList);
      } catch (_) {
        // Keep the first response if the retry fails.
      }
    }

    var merged = info;
    // The student/<code>.do profile often omits name/college/major/grade;
    // xkxf.do (credit info) carries them. Best-effort merge so the home page
    // shows the real name instead of "同学".
    final initialBatch = initialChoice.batch;
    if (_info != null && initialBatch != null) {
      try {
        final credit = await _info.fetchCreditInfo(
          studentCode: res.studentCode,
          electiveBatchCode: initialBatch.code,
          batchType: initialBatch.batchType,
        );
        if (credit.raw.isNotEmpty) merged = info.mergeFromCredit(credit);
      } catch (_) {
        // Non-fatal: keep the sparser profile.
      }
    }
    student = merged;
    batches = batchList;
    activeBatch = initialBatch;
  }

  /// The silent path invoked by ApiClient on expiry (e.g. server restart /
  /// cookie expiry). Re-logins headlessly using the stored credentials + OCR,
  /// retrying a few times through transient failures (server flaky right after a
  /// restart) and OCR misreads. Returns a fresh token or null.
  Future<String?> _onExpired() async {
    if (!silentReloginEnabled || maxSilentReloginAttempts == 0) {
      lastFailure = '自动重新登录已关闭';
      onSilentReloginFailed?.call();
      return null;
    }
    final last = _lastSilentRelogin;
    if (contestedGuardEnabled &&
        last != null &&
        DateTime.now().difference(last) < contestedWindow) {
      contested = true;
      lastFailure = '刚重新登录又被踢下线，账号可能正在别处使用';
      onSilentReloginFailed?.call();
      return null;
    }
    final token = await _silentRelogin();
    if (token == null) {
      onSilentReloginFailed?.call();
    } else {
      _lastSilentRelogin = DateTime.now();
      contested = false;
      onSilentReloginSucceeded?.call();
    }
    return token;
  }

  /// One captcha fetch + OCR + login per attempt, at most
  /// [maxSilentReloginAttempts] times (or [maxAttemptsOverride] when specified).
  /// Each captcha fetch is a server request, and the school's gateway blocks
  /// clients that hammer vcode.do, so the budget is deliberately small.
  Future<String?> _silentRelogin({int? maxAttemptsOverride}) async {
    final name = _loginName;
    final pw = _password;
    if (name == null || pw == null) {
      lastFailure = '没有保存的密码';
      return null;
    }
    lastFailure = '';
    var misreads = 0;
    var unreadable = 0;
    String? lastError;

    final budget = maxAttemptsOverride ?? maxSilentReloginAttempts;
    final unlimited = budget < 0;
    for (var attempt = 1;
        unlimited || attempt <= budget;
        attempt++) {
      // Stop immediately if credentials were cleared (explicit logout).
      if (_loginName != name || _password != pw) {
        lastFailure = '已退出登录';
        return null;
      }
      if (attempt > 1) {
        // Space retries out so the captcha endpoint's rate limit (which blocks
        // the client outright) is not tripped.
        await Future<void>.delayed(
          unlimited
              ? Duration(seconds: (2 * (attempt - 1)).clamp(2, 30))
              : const Duration(milliseconds: 250),
        );
        if (_loginName != name || _password != pw) {
          lastFailure = '已退出登录';
          return null;
        }
      }
      try {
        final challenge = await _auth.fetchCaptcha();
        final solved = await _solver.solve(challenge.imageBytes);
        if (solved == null || solved.isEmpty) {
          // OCR couldn't read it — nothing to submit headlessly. Try a fresh one.
          unreadable++;
          continue;
        }
        final res = await _auth.login(
          loginName: name,
          password: pw,
          verifyCode: solved,
          vtoken: challenge.vtoken,
        );
        return res.token;
      } on LoginException catch (e) {
        // Wrong password won't fix itself — stop. Wrong captcha (3) → retry.
        if (e.code == '2') {
          lastFailure = e.message;
          return null;
        }
        if (e.code == '3') {
          misreads++;
        } else {
          lastError = e.message;
        }
      } on AppError catch (e) {
        if (e.kind == AppErrorKind.account ||
            e.kind == AppErrorKind.maintenanceOrThrottle ||
            e.kind == AppErrorKind.cancelled ||
            (unlimited && e.kind == AppErrorKind.campusNetwork)) {
          lastFailure = e.message;
          return null;
        }
        lastError = e.message;
        // Transient (server restarting / busy) → brief capped backoff before
        // the next attempt (skip sleeping when this was the last attempt).
        if (unlimited || attempt < budget) {
          await Future<void>.delayed(
            Duration(milliseconds: (500 * attempt).clamp(500, 15000)),
          );
        }
      } catch (e) {
        lastError = '$e';
        if (unlimited || attempt < budget) {
          await Future<void>.delayed(
            Duration(milliseconds: (500 * attempt).clamp(500, 15000)),
          );
        }
      }
    }
    final tried = misreads + unreadable;
    lastFailure = tried > 0
        ? '验证码自动识别连续 $tried 次未通过（识别错 $misreads 次，无法识别 $unreadable 次）'
        : (lastError ?? '自动重新登录未成功');
    return null;
  }
}
