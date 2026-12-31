/// Course browsing + selection controller for one account.
///
/// Holds the loaded course rows per kind, drives queries through the
/// account's CourseService, and exposes actions to grab immediately or add a
/// class to the monitor. The whole-school catalogue (全校课程) uses a durable
/// complete snapshot and local search; other kinds keep their live queries.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import '../core/constants.dart';
import '../data/catalog_repository.dart';
import '../data/course_advisor.dart' show availableSeats;
import '../data/course_cache.dart';
import '../data/course_facets.dart';
import '../data/course_service.dart';
import '../data/enroll_service.dart';
import '../data/models.dart';
import '../data/monitor_engine.dart';

/// Server-side choices are dictionary codes; local facets are display values
/// from the classes themselves and need no dictionary or connection.
class CourseFilters {
  const CourseFilters({
    this.publicType,
    this.department,
    this.creditType,
    this.credit,
    this.official = const {},
    this.hideConflict = false,
    this.onlyAvailable = false,
    this.onlyOnline = false,
  });

  /// 通识类别 (publicCourseTypeName), null = all.
  final String? publicType;

  /// 开课单位 (departmentName), null = all.
  final String? department;
  final String? creditType;
  final String? credit;
  final Map<CourseFacet, DictEntry> official;
  final bool hideConflict;

  /// Hide classes with no remaining seats (正选) / first-choice seats (预选).
  final bool onlyAvailable;

  /// Only MOOC classes (智慧树 / 学习通 / 知到).
  final bool onlyOnline;

  bool get isActive => official.isNotEmpty || hasLocalFilters;

  bool get hasLocalFilters =>
      publicType != null ||
      department != null ||
      creditType != null ||
      credit != null ||
      hideConflict ||
      onlyAvailable ||
      onlyOnline;

  CourseFilters select(CourseFacet field, DictEntry? entry) {
    if (official[field]?.code == entry?.code) return this;
    final next = {...official};
    if (entry == null) {
      next.remove(field);
    } else {
      next[field] = entry;
    }
    if (field == CourseFacet.grade || field == CourseFacet.college) {
      next.remove(CourseFacet.major);
    }
    return copyWith(official: Map.unmodifiable(next));
  }

  CourseFilters copyWith({
    Object? publicType = _keep,
    Object? department = _keep,
    Object? creditType = _keep,
    Object? credit = _keep,
    Map<CourseFacet, DictEntry>? official,
    bool? hideConflict,
    bool? onlyAvailable,
    bool? onlyOnline,
  }) =>
      CourseFilters(
        publicType:
            publicType == _keep ? this.publicType : publicType as String?,
        department:
            department == _keep ? this.department : department as String?,
        creditType:
            creditType == _keep ? this.creditType : creditType as String?,
        credit: credit == _keep ? this.credit : credit as String?,
        official: official ?? this.official,
        hideConflict: hideConflict ?? this.hideConflict,
        onlyAvailable: onlyAvailable ?? this.onlyAvailable,
        onlyOnline: onlyOnline ?? this.onlyOnline,
      );

  static const _keep = Object();
}

// A grouped flat row inherits the *first* class's metadata. Never use it as
// evidence about the other classes, which can have different departments.
String _department(CourseRow row, TeachingClass tc) =>
    (tc.raw['departmentName'] ??
            (row.raw.containsKey('teachingClassID') ? '' : row.departmentName))
        .toString()
        .trim();

String _category(CourseRow row, TeachingClass tc) =>
    (tc.raw['publicCourseTypeName'] ??
            (row.raw.containsKey('teachingClassID')
                ? ''
                : row.raw['publicCourseTypeName'] ?? ''))
        .toString()
        .trim();

String _creditType(CourseRow row, TeachingClass tc) {
  final data = tc.raw;
  // XFLB isn't returned by every deployment. Don't infer a category from
  // numeric credits; the exact number is a separate offline facet.
  return (data['creditTypeName'] ?? data['creditCategoryName'] ??
          data['XFLB'] ?? data['xflb'] ?? data['creditType'] ?? '')
      .toString()
      .trim();
}

String _credit(CourseRow row, TeachingClass tc) =>
    tc.credit.isEmpty && !row.raw.containsKey('teachingClassID')
        ? row.credit
        : tc.credit;

class _LocalOptions {
  _LocalOptions(this.rows);
  final List<CourseRow> rows;

  late final publicTypes = _facet(_category);
  late final departments = _facet(_department);
  late final creditTypes = _facet(_creditType);
  late final credits = _facet(_credit);
  late final hasOnline = rows.any((r) => r.teachingClasses.any((tc) => tc.isOnline));

  List<String> _facet(String Function(CourseRow, TeachingClass) pick) {
    final values = <String>{};
    for (final row in rows) {
      for (final tc in row.teachingClasses) {
        final value = pick(row, tc);
        if (value.isNotEmpty) values.add(value);
      }
    }
    return values.toList();
  }
}

class CoursesState {
  CoursesState({
    this.kind = CourseKind.fankc,
    this.query = '',
    this.volunteerRound = false,
    this.rows = const [],
    this.loading = false,
    this.error,
    this.loadedOnce = false,
    this.filters = const CourseFilters(),
    this.page = 0,
    this.totalCount = 0,
    this.cachedAt,
    this.catalogComplete = false,
    this.catalogDownloaded = 0,
  }) : _cachedFiltered = null,
       _options = _LocalOptions(rows);

  CoursesState._cached({
    required this.kind,
    required this.query,
    required this.volunteerRound,
    required this.rows,
    required this.loading,
    required this.error,
    required this.loadedOnce,
    required this.filters,
    required this.page,
    required this.totalCount,
    required this.cachedAt,
    required this.catalogComplete,
    required this.catalogDownloaded,
    required this._cachedFiltered,
    required this._options,
  });

  final CourseKind kind;
  final String query;
  final bool volunteerRound;
  final List<CourseRow> rows;
  final bool loading;
  final String? error;
  final bool loadedOnce;
  final CourseFilters filters;

  /// Local catalogue page and remote teaching-class count.
  final int page;
  final int totalCount;
  final bool catalogComplete;
  final int catalogDownloaded;

  /// When [rows] came from the on-device cache and a refresh is still
  /// running; null once the list is fresh from the server.
  final DateTime? cachedAt;

  final List<CourseRow>? _cachedFiltered;
  final _LocalOptions _options;

  bool get paged => kind.isBrowseOnly;
  int get pageCount => !paged || filteredRows.isEmpty
      ? 0
      : (filteredRows.length / CoursesController.catalogPageSize).ceil();

  List<String> get publicTypes => _options.publicTypes;
  List<String> get departments => _options.departments;
  List<String> get creditTypes => _options.creditTypes;
  List<String> get credits => _options.credits;
  bool get hasOnline => _options.hasOnline;

  /// Filtering is computed once per immutable state, and reused across pages.
  late final List<CourseRow> filteredRows = _cachedFiltered ?? _filterRows();
  late final List<CourseRow> visibleRows = paged
      ? filteredRows
          .skip(page * CoursesController.catalogPageSize)
          .take(CoursesController.catalogPageSize)
          .toList()
      : filteredRows;

  List<CourseRow> _filterRows() {
    final f = filters;
    final q = paged ? query.trim().toLowerCase() : '';
    if (!f.hasLocalFilters && q.isEmpty) return rows;
    final out = <CourseRow>[];
    for (final r in rows) {
      final matchTeacher = q.isNotEmpty &&
          !r.courseName.toLowerCase().contains(q) &&
          !r.courseNumber.toLowerCase().contains(q);
      if (!matchTeacher && !f.hasLocalFilters) {
        out.add(r);
        continue;
      }
      final classes = r.teachingClasses.where((tc) {
        if (matchTeacher && !tc.teacherName.toLowerCase().contains(q)) {
          return false;
        }
        if (f.publicType != null && _category(r, tc) != f.publicType) return false;
        if (f.department != null && _department(r, tc) != f.department) return false;
        if (f.creditType != null && _creditType(r, tc) != f.creditType) return false;
        if (f.credit != null && _credit(r, tc) != f.credit) return false;
        if (f.onlyOnline && !tc.isOnline) return false;
        if (f.hideConflict &&
            (tc.isConflict || tc.conflictDesc.isNotEmpty ||
                !const {'0', 'false'}.contains('${tc.raw['isConflict']}'.trim()))) {
          return false;
        }
        return !f.onlyAvailable ||
            (availableSeats(tc, volunteerRound: volunteerRound) ?? 0) > 0;
      }).toList();
      if (classes.isEmpty) continue;
      out.add(classes.length == r.teachingClasses.length
          ? r
          : r.withClasses(classes));
    }
    return out;
  }

  CoursesState copyWith({
    CourseKind? kind,
    String? query,
    bool? volunteerRound,
    List<CourseRow>? rows,
    bool? loading,
    String? error,
    bool clearError = false,
    bool? loadedOnce,
    CourseFilters? filters,
    int? page,
    int? totalCount,
    bool? catalogComplete,
    int? catalogDownloaded,
    Object? cachedAt = _keep,
  }) {
    final nextKind = kind ?? this.kind;
    final nextQuery = query ?? this.query;
    final nextRows = rows ?? this.rows;
    final nextFilters = filters ?? this.filters;
    final sameRows = identical(nextRows, this.rows);
    final sameFilterInputs =
        sameRows &&
        nextKind == this.kind &&
        nextQuery == this.query &&
        (volunteerRound ?? this.volunteerRound) == this.volunteerRound &&
        identical(nextFilters, this.filters);
    return CoursesState._cached(
      kind: nextKind,
      query: nextQuery,
      volunteerRound: volunteerRound ?? this.volunteerRound,
      rows: nextRows,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      loadedOnce: loadedOnce ?? this.loadedOnce,
      filters: nextFilters,
      page: page ?? this.page,
      totalCount: totalCount ?? this.totalCount,
      catalogComplete: catalogComplete ?? this.catalogComplete,
      catalogDownloaded: catalogDownloaded ?? this.catalogDownloaded,
      cachedAt: cachedAt == _keep ? this.cachedAt : cachedAt as DateTime?,
      cachedFiltered: sameFilterInputs ? filteredRows : null,
      options: sameRows ? _options : _LocalOptions(nextRows),
    );
  }

  static const _keep = Object();
}

class CoursesController extends StateNotifier<CoursesState> {
  CoursesController(this._ref, this.accountId) : super(CoursesState());

  static const int catalogPageSize = 100;

  final Ref _ref;
  final String accountId;
  CourseService get _course =>
      _ref.read(sessionScopeProvider(accountId)).course;
  CourseCache get _cache => _ref.read(courseCacheProvider);
  EnrollService get _enroll =>
      _ref.read(sessionScopeProvider(accountId)).enroll;
  SessionState get _session => _ref.read(sessionControllerProvider(accountId));
  int _loadGeneration = 0;
  String? _lastScopeKey;

  CatalogRepository? _catalog;

  CatalogScope? _catalogScope() {
    final session = _session;
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) return null;
    return CatalogScope(
        accountId: accountId,
        origin: _ref.read(sessionScopeProvider(accountId)).client.origin,
        studentCode: student.studentCode,
        campus: student.campus,
        batchCode: batch.code,
        term: batch.schoolTermName);
  }

  void _showCatalog(CatalogStatus status) {
    if (!mounted || !state.paged) return;
    state = state.copyWith(
      rows: status.rows,
      loading: status.loading,
      loadedOnce: true,
      totalCount: status.total,
      catalogComplete: status.complete,
      catalogDownloaded: status.downloaded,
      cachedAt: status.savedAt,
      error: status.error,
      clearError: status.error == null,
    );
    if (state.page > 0 && state.page >= state.pageCount) {
      state = state.copyWith(page: 0);
    }
  }

  /// Called for enrollment revisions too: complete catalogues remain untouched.
  void scopeChanged() => unawaited(load());

  @override
  void dispose() {
    _loadGeneration++;
    _catalog?.dispose();
    super.dispose();
  }

  void setKind(CourseKind kind, {String? courseCode}) {
    if (kind == state.kind && courseCode == null) return;
    // Filters are category-specific (the catalogue has no capacity or
    // conflict data, and a 网课 switch carried over would hide every row).
    state = CoursesState(kind: kind, query: courseCode ?? state.query);
    unawaited(load());
  }

  void setQuery(String q) {
    if (state.paged) {
      state = state.copyWith(query: q, page: 0);
    } else if (state.query != q) {
      _resetLiveQuery(q, state.filters);
    }
  }

  void _resetLiveQuery(String query, CourseFilters filters) {
    // Invalidate both the visible result and any request still on the wire.
    // Only a cache hit for this exact query may be shown if loading fails.
    _loadGeneration++;
    state = CoursesState(
      kind: state.kind,
      query: query,
      volunteerRound: state.volunteerRound,
      filters: filters,
    );
  }

  void setFilters(CourseFilters f) {
    if (!state.paged &&
        courseQueryContent(state.kind, state.query, f.official) !=
            courseQueryContent(state.kind, state.query, state.filters.official)) {
      _resetLiveQuery(state.query, f);
      unawaited(load());
    } else {
      state = state.copyWith(filters: f, page: 0);
    }
  }

  Future<void> goToPage(int page) async {
    if (!state.paged || page < 0 || page >= state.pageCount) return;
    state = state.copyWith(page: page);
  }

  /// An explicit user action, unlike entry/search/enrollment invalidation.
  Future<void> refreshCatalogOrCourses() async {
    if (!state.paged) return load();
    await load();
    await _catalog?.refresh();
  }

  Future<void> load() async {
    final generation = ++_loadGeneration;
    final scope = _catalogScope();
    final key = scope?.key;
    if (_lastScopeKey != null && _lastScopeKey != key) {
      // A background catalogue may still exist while a live tab is shown.
      // Both belong to the old scope and must be invalidated together.
      _catalog?.dispose();
      _catalog = null;
      state = CoursesState(kind: state.kind, query: state.query);
    }
    _lastScopeKey = key;
    if (scope == null) {
      state = CoursesState(
        kind: state.kind,
        query: state.query,
        error: '请先在首页选择一个选课轮次',
        loadedOnce: true,
      );
      return;
    }
    final batch = _session.activeBatch!;
    // A round only exposes some kinds (its display* flags); if the current
    // kind is hidden here, fall back to the first one the round shows.
    var kind = state.kind;
    if (!batch.showsKind(kind)) {
      kind = CourseKind.values.firstWhere(batch.showsKind, orElse: () => kind);
    }
    if (kind != state.kind) {
      state = CoursesState(kind: kind, query: state.query);
    }
    if (kind.isBrowseOnly) {
      _catalog ??= CatalogRepository(
        _ref.read(storageProvider),
        _course,
        scope,
        onChanged: _showCatalog,
      );
      _showCatalog(_catalog!.status);
      unawaited(_catalog!.ensureLoaded());
      return;
    }
    final content = courseQueryContent(kind, state.query, state.filters.official);
    final cacheKey = CourseCache.key(
      accountId: accountId,
      batchCode: batch.code,
      kind: kind.code,
      // Same account and round code may be reused across campuses or terms.
      query: jsonEncode([scope.studentCode, scope.campus, scope.term, content]),
      origin: scope.origin,
    );
    // Show the last known rows at once; the fresh list replaces them.
    final cached = state.rows.isEmpty ? _cache.read(cacheKey) : null;
    state = state.copyWith(
      kind: kind,
      volunteerRound: batch.isVolunteerRound,
      loading: true,
      clearError: true,
      rows: cached == null ? null : CourseService.rowsFromJson(cached.rows),
      totalCount: cached?.totalCount,
      loadedOnce: cached != null ? true : null,
      cachedAt: cached?.savedAt,
    );
    try {
      final rows = await _course.fetchCourses(
        kind: kind,
        studentCode: scope.studentCode,
        campus: scope.campus,
        batchCode: batch.code,
        queryContent: content,
      );
      const total = 0;
      if (!mounted || generation != _loadGeneration) return;
      state = state.copyWith(
        rows: rows,
        totalCount: total,
        loading: false,
        loadedOnce: true,
        cachedAt: null,
      );
      unawaited(_cache.write(cacheKey, [for (final r in rows) r.raw],
          totalCount: total));
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      // Keep the cached rows on screen; the banner explains the failed refresh.
      state = state.copyWith(error: '$e', loading: false, loadedOnce: true);
    }
  }

  /// Refreshes live capacity for a single teaching class in-place.
  Future<TeachingClass> refresh(TeachingClass tc) async {
    final student = _session.student;
    if (student == null) return tc;
    final generation = _loadGeneration;
    final fresh = await _course.refreshCapacity(tc, student.studentCode);
    if (!mounted || generation != _loadGeneration) return fresh;
    _replaceTc(fresh);
    return fresh;
  }

  void _replaceTc(TeachingClass fresh) {
    state = state.copyWith(rows: [
      for (final row in state.rows)
        row.withClasses([
          for (final tc in row.teachingClasses)
            tc.teachingClassId == fresh.teachingClassId ? fresh : tc,
        ]),
    ]);
  }

  /// Immediate manual grab (used when a seat is already open).
  Future<EnrollOutcome> grabNow(
    TeachingClass tc, {
    String? testTeachingClassId,
    String? bookSelection,
    String? volunteerGrade,
  }) async {
    final session = _session;
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) {
      return EnrollOutcome(success: false, code: '0', message: '请先选择选课轮次');
    }
    final outcome = await _enroll.addCourse(
      tc: tc,
      studentCode: student.studentCode,
      batchCode: batch.code,
      campus: student.campus,
      kind: state.kind,
      selectedTestTeachingClassId: testTeachingClassId,
      bookSelection: bookSelection,
      textbookOrderingOpen: batch.canSelectBook,
      volunteerGrade: volunteerGrade,
    );
    if (outcome.success || outcome.pending) {
      bumpSelectionRevision(_ref, accountId);
    }
    return outcome;
  }

  /// The watch id a class would get, so the tile can show its watched state.
  String watchIdFor(TeachingClass tc) =>
      '${_session.activeBatch?.code}:${tc.teachingClassId}';

  /// Adds a teaching class to the monitor for auto-grab.
  Watch addToMonitor(
    TeachingClass tc, {
    String? testTeachingClassId,
    String? bookSelection,
    String? volunteerGrade,
    bool allowConflict = false,
  }) {
    final session = _session;
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) {
      throw StateError('请先选择选课轮次');
    }
    final watch = Watch(
      id: watchIdFor(tc),
      teachingClass: tc,
      kind: state.kind,
      batchCode: batch.code,
      studentCode: student.studentCode,
      campus: student.campus,
      selectedTestTeachingClassId: testTeachingClassId,
      bookSelection: bookSelection,
      textbookOrderingOpen: batch.canSelectBook,
      volunteerGrade: volunteerGrade,
      allowConflict: allowConflict,
    );
    _ref.read(sessionScopeProvider(accountId)).engine.addWatch(watch);
    return watch;
  }

  void removeFromMonitor(TeachingClass tc) => _ref
      .read(sessionScopeProvider(accountId))
      .engine
      .removeWatch(watchIdFor(tc));

  /// Volunteer grades the course still accepts (预选 rounds only).
  Future<List<VolunteerGrade>> fetchVolunteerGrades(TeachingClass tc) async {
    final session = _session;
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) return const [];
    return _course.fetchCourseVolunteerGrades(
      tc: tc,
      studentCode: student.studentCode,
      batchCode: batch.code,
      kind: state.kind,
    );
  }

  /// Loads experiment classes for a class that has hasTest==1.
  Future<List<Map<String, dynamic>>> fetchTestCourses(TeachingClass tc) async {
    final session = _session;
    final student = session.student;
    final batch = session.activeBatch;
    if (student == null || batch == null) return const [];
    return _course.fetchTestCourses(
      tc: tc,
      studentCode: student.studentCode,
      batchCode: batch.code,
      campus: student.campus,
      kind: state.kind,
    );
  }
}

/// One controller per account, so switching accounts never mixes lists.
final coursesOfProvider =
    StateNotifierProvider.family<CoursesController, CoursesState, String>(
        (ref, id) {
  final controller = CoursesController(ref, id);
  ref.listen<int>(
      selectionDataRevisionProvider(id), (_, __) => controller.scopeChanged());
  ref.listen<SessionState>(sessionControllerProvider(id), (previous, next) {
    if (previous?.student?.studentCode != next.student?.studentCode ||
        previous?.student?.campus != next.student?.campus ||
        previous?.activeBatch?.code != next.activeBatch?.code ||
        previous?.activeBatch?.schoolTermName !=
            next.activeBatch?.schoolTermName) {
      controller.scopeChanged();
    }
  });
  return controller;
});
