/// Enrollment: add (grab), drop, exchange volunteers and poll processing status.
///
/// The add path is deliberately split into "resolve" (build the exact param,
/// possibly needing a test class / textbook string) and "submit" (fire
/// volunteer.do). The monitor pre-resolves the param the instant it starts
/// watching, so when a seat opens the submit is a single round-trip with zero
/// decision-making in the hot path — that's the "抢课快人一步" guarantee.
library;

import '../core/constants.dart';
import '../core/errors.dart';
import 'api_client.dart';
import 'models.dart';
import 'param_builders.dart';

/// Outcome of an enrollment submission.
class EnrollOutcome {
  EnrollOutcome({
    required this.success,
    required this.code,
    required this.message,
    this.shape,
    this.pending = false,
  });

  final bool success;

  /// Submitted but the server had not decided yet when polling gave up.
  final bool pending;
  final String code;
  final String message;

  /// Which submission shape was used (for add).
  final AddShape? shape;

  @override
  String toString() =>
      'EnrollOutcome(success=$success, code=$code, msg=$message)';
}

class EnrollService {
  EnrollService(this._client);

  final ApiClient _client;

  /// Submits a pre-built add param. This is the hot-path call — no logic, just
  /// the POST — so a grab is as fast as the network allows.
  Future<EnrollOutcome> submitAdd(AddParamPlan plan) async {
    final res = await _client.postForm(Api.volunteer, plan.form);
    return EnrollOutcome(
      success: res.ok,
      code: res.code,
      message: res.msg.isEmpty ? (res.ok ? '提交成功' : '提交失败') : res.msg,
      shape: plan.shape,
    );
  }

  /// Manual selection: resolve, submit, then wait for studentstatus.do like
  /// the official page, so the user is never told a rejected add succeeded.
  Future<EnrollOutcome> addCourse({
    required TeachingClass tc,
    required String studentCode,
    required String batchCode,
    required String campus,
    required CourseKind kind,
    String? selectedTestTeachingClassId,
    String? bookSelection,
    bool textbookOrderingOpen = true,
    String? volunteerGrade,
  }) async {
    final plan = resolveAddParam(
      tc: tc,
      studentCode: studentCode,
      electiveBatchCode: batchCode,
      campus: campus,
      kind: kind,
      selectedTestTeachingClassId: selectedTestTeachingClassId,
      bookSelection: bookSelection,
      textbookOrderingOpen: textbookOrderingOpen,
      volunteerGrade: volunteerGrade,
    );
    final outcome = await submitAdd(plan);
    if (!outcome.success) return outcome;
    // volunteer.do only queues the add; the seat is decided afterwards.
    final status = await confirmStatus(studentCode);
    if (status.code == '1') {
      return EnrollOutcome(
          success: true,
          code: status.code,
          message: status.msg.isEmpty ? '选课成功' : status.msg,
          shape: plan.shape);
    }
    return EnrollOutcome(
      success: false,
      code: status.code,
      message: status.code == '-1'
          ? (status.msg.isEmpty ? '选课未成功' : status.msg)
          : '已提交，服务器还在处理，稍后到「我的」查看结果',
      shape: plan.shape,
      pending: status.code != '-1',
    );
  }

  /// Drops a selected class.
  Future<EnrollOutcome> dropCourse({
    required String teachingClassId,
    required String studentCode,
    required String batchCode,
    String isMajor = '1',
  }) async {
    final form = buildDeleteVolunteerParam(
      studentCode: studentCode,
      electiveBatchCode: batchCode,
      teachingClassId: teachingClassId,
      isMajor: isMajor,
    );
    final res = await _client.getJson(
      Api.deleteVolunteer,
      query: form,
      addTimestamp: true,
    );
    return _finishChange(res, studentCode, '退选');
  }

  /// selectedvolunteerBS.js issues a GET despite this being a mutation.
  /// Swapping a second time undoes the first swap: never replay on re-login.
  Future<EnrollOutcome> exchangeVolunteer({
    required VolunteerExchange exchange,
    required String studentCode,
    required String batchCode,
  }) async {
    final res = await _client.getJson(
      Api.exchangeVolunteer,
      query: buildExchangeVolunteerParam(
        studentCode: studentCode,
        electiveBatchCode: batchCode,
        exchange: exchange,
      ),
      allowRelogin: false,
    );
    return _finishChange(res, studentCode, '调整志愿');
  }

  Future<EnrollOutcome> _finishChange(
    ApiResult res,
    String studentCode,
    String action,
  ) async {
    if (!res.ok) {
      return EnrollOutcome(
        success: false,
        code: res.code,
        message: res.msg.isEmpty ? '$action失败' : res.msg,
      );
    }
    // Like adds, these changes are queued; the official page waits for
    // studentstatus.do before reporting the outcome.
    final status = await confirmStatus(studentCode);
    if (status.code == '1') {
      return EnrollOutcome(
        success: true,
        code: status.code,
        message: status.msg.isEmpty ? '$action成功' : status.msg,
      );
    }
    return EnrollOutcome(
      success: false,
      code: status.code,
      message: status.code == '-1'
          ? (status.msg.isEmpty ? '$action未成功' : status.msg)
          : '已提交$action，服务器还在处理，稍后刷新查看结果',
      pending: status.code != '-1',
    );
  }

  /// Polls the post-operation processing status. The server processes add/drop
  /// asynchronously; this confirms the final result.
  Future<ApiResult> pollStatus(String studentCode) {
    return _client.postForm(
        Api.studentStatus, buildStudentStatusParam(studentCode));
  }

  /// Polls status until it settles or [attempts] is exhausted. Returns the
  /// last result. Used after a successful submit to confirm the seat stuck.
  ///
  /// The official page polls studentstatus.do once a second, up to ten times,
  /// and treats code "1" as processed and "-1" as rejected (msg says why);
  /// anything else means the queue is still working.
  Future<ApiResult> confirmStatus(
    String studentCode, {
    int attempts = 10,
    Duration interval = const Duration(milliseconds: 500),
  }) async {
    ApiResult? last;
    var transientErrors = 0;
    for (var i = 0; i < attempts; i++) {
      if (i > 0) await Future<void>.delayed(interval);
      try {
        last = await pollStatus(studentCode);
        transientErrors = 0;
        if (last.code == '1' || last.code == '-1') return last;
      } on AppError catch (e) {
        if (e.isHardStop || !e.retryable) rethrow;
        transientErrors++;
        if (transientErrors > 2 || i + 1 >= attempts) {
          if (last != null) return last;
          rethrow;
        }
      } catch (_) {
        transientErrors++;
        if (transientErrors > 2 || i + 1 >= attempts) {
          if (last != null) return last;
          rethrow;
        }
      }
    }
    return last ?? await pollStatus(studentCode);
  }
}
