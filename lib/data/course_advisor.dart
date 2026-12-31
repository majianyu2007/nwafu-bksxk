/// Read-only credit advice. Selection credits, completed credits and a plan's
/// last audit are different ledgers: never add them together.
library;

import '../core/constants.dart';
import 'degree_audit.dart';
import 'edu_models.dart';
import 'models.dart';

bool sameStudent(String? studentCode, String? eduUsername) =>
    studentCode != null &&
    studentCode.trim().isNotEmpty &&
    studentCode.trim() == eduUsername?.trim();

/// An unknown denominator or numerator is not evidence of open seats.
int? availableSeats(TeachingClass tc, {required bool volunteerRound}) {
  if (!volunteerRound && tc.isFull) return 0;
  final capacity = int.tryParse('${tc.raw['classCapacity']}');
  final count = int.tryParse(
    '${tc.raw[volunteerRound ? 'numberOfFirstVolunteer' : 'numberOfSelected']}',
  );
  if (capacity == null || capacity < 0 || count == null || count < 0) {
    return null;
  }
  return count >= capacity ? 0 : capacity - count;
}

final _range = RegExp(r'^(\d+(?:\.\d+)?)\s*(?:[-~～—至]\s*(\d+(?:\.\d+)?)?)?$');
final _edition = RegExp(r'-\d{4}版$');
final _spaces = RegExp(r'\s+');
String _key(String label) => label.replaceAll(_spaces, '');

/// `1-2` means at least 1, not 2. `2-` has no stated upper bound. Missing
/// earned credit means unknown, even if xkxf.do also reports a selected total.
class PublicCreditGap {
  PublicCreditGap(this.requirement) {
    final match = _range.firstMatch(requirement.required.trim());
    if (match == null) return;
    final lower = double.tryParse(match[1]!);
    final upper = double.tryParse(match[2] ?? '');
    final earned = double.tryParse(requirement.earned);
    if (lower == null ||
        !lower.isFinite ||
        earned == null ||
        !earned.isFinite ||
        earned < 0 ||
        (upper != null && (!upper.isFinite || upper < lower))) {
      return;
    }
    missing = (lower - earned).clamp(0, lower);
    if (upper != null) room = (upper - earned).clamp(0, upper);
  }

  final CreditRequirement requirement;
  double? missing;
  double? room;
}

/// Course-group names sometimes omit the edition suffix. Only bridge an
/// omitted suffix when the base name is unique. Never cross two editions.
class _Categories<T extends Object> {
  final _exact = <String, T?>{};
  final _base = <String, T?>{};

  void add(String name, T value) {
    final key = _key(name);
    if (key.isEmpty) return;
    final base = key.replaceFirst(_edition, '');
    _exact[key] = _exact.containsKey(key) ? null : value;
    _base[base] = _base.containsKey(base) ? null : value;
  }

  T? lookup(String name) {
    final key = _key(name);
    if (_exact.containsKey(key)) return _exact[key];
    final base = key.replaceFirst(_edition, '');
    if (key != base && !_exact.containsKey(base)) return null;
    return _base[base];
  }
}

class CourseSuggestion {
  const CourseSuggestion({
    required this.row,
    required this.teachingClass,
    required this.reason,
    required this.gap,
    required this.credit,
    required this.seats,
    required this.conflictChecked,
  });

  final CourseRow row;
  final TeachingClass teachingClass;
  final String reason;
  // No number when we only know the course is compulsory within the plan.
  final double? gap;
  final double credit;
  final int? seats;
  final bool conflictChecked;

  static int _compare(CourseSuggestion a, CourseSuggestion b) {
    // Put verified, open classes first; then prefer the closest credit fit.
    int flags(CourseSuggestion c) =>
        (c.conflictChecked ? 0 : 4) +
        (c.seats == null ? 2 : 0) +
        (c.gap == null ? 1 : 0);
    final certainty = flags(a).compareTo(flags(b));
    if (certainty != 0) return certainty;
    if (a.gap != null) {
      final fit = (a.gap! - a.credit).abs().compareTo(
        (b.gap! - b.credit).abs(),
      );
      if (fit != 0) return fit;
    }
    final capacity = (b.seats ?? 0).compareTo(a.seats ?? 0);
    return capacity != 0
        ? capacity
        : a.teachingClass.teachingClassId.compareTo(
            b.teachingClass.teachingClassId,
          );
  }
}

/// A number takes precedence over a title: different numbers can share a name.
/// Fall back to the normalized title if either side is missing its number.
class _Taken {
  final _codes = <String>{};
  final _titles = <String>{};
  final _uncodedTitles = <String>{};
  final _classes = <String>{};

  void add(String code, String title, [String id = '']) {
    code = code.trim();
    title = _key(stripCourseTag(title));
    if (code.isNotEmpty) _codes.add(code);
    if (id.isNotEmpty) _classes.add(id);
    if (title.isNotEmpty) {
      _titles.add(title);
      if (code.isEmpty) _uncodedTitles.add(title);
    }
  }

  bool contains(CourseRow row, TeachingClass tc) {
    if (_classes.contains(tc.teachingClassId) ||
        _codes.contains(row.courseNumber) ||
        _codes.contains(tc.courseNumber) ||
        _codes.contains(tc.raw['sameCourseNumber']) ||
        _codes.contains(tc.raw['replaceCourseNumber']) ||
        _codes.contains(row.raw['replaceCourseNumber'])) {
      return true;
    }
    final names = row.courseNumber.isEmpty && tc.courseNumber.isEmpty
        ? _titles
        : _uncodedTitles;
    if (names.isEmpty) return false;
    return names.contains(_key(stripCourseTag(row.courseName))) ||
        names.contains(_key(stripCourseTag(tc.courseName)));
  }
}

/// Non-overlapping audit gaps. A parent flagged as passed can contain
/// optional groups whose individual numerical targets are still unmet.
List<DegreeGroup> planGaps(DegreePlan plan) {
  final gaps = <DegreeGroup>[];
  void visit(DegreeGroup group) {
    if (group.passed) return;
    final before = gaps.length;
    for (final child in group.children) {
      visit(child);
    }
    if (before == gaps.length && group.short) gaps.add(group);
  }

  for (final group in plan.groups) {
    visit(group);
  }
  return gaps;
}

/// Do not guess a plan when multiple majors/minors exist.
DegreePlan? planFor(List<DegreePlan> plans, CourseKind kind) {
  final minor = kind == CourseKind.fxkc;
  return plans
      .where(
        (plan) =>
            plan.kind == (minor ? '辅修' : '主修') ||
            (!minor && plan.kind.isEmpty && plans.length == 1),
      )
      .singleOrNull;
}

/// Matches individual classes rather than the first class of a grouped row.
/// Searching a different category, department or title is never evidence of
/// membership in an audit group.
List<CourseSuggestion> suggestCourses({
  required CourseKind kind,
  required String batchCode,
  required bool volunteerRound,
  required List<CourseRow> rows,
  required List<TeachingClass> selected,
  required List<PublicCreditGap> publicGaps,
  required DegreePlan? plan,
  required List<GradeRecord> grades,
}) {
  if (kind.isBrowseOnly ||
      kind == CourseKind.cxkc ||
      kind == CourseKind.fawkc) {
    return const [];
  }
  final gaps = plan == null ? const <DegreeGroup>[] : planGaps(plan);
  final openGroups = {
    for (final g in gaps)
      if ((g.selected ?? 0) < g.missing) g,
  };
  final byName = _Categories<DegreeGroup>();
  final byId = <String, DegreeGroup>{};
  if (plan != null) {
    for (final group in plan.allGroups) {
      byName.add(group.name, group);
      if (group.id.isNotEmpty) byId[group.id] = group;
    }
  }
  final requirements = _Categories<PublicCreditGap>();
  for (final req in publicGaps) {
    requirements.add(req.requirement.category, req);
  }
  final checkCompulsory =
      (kind == CourseKind.fankc || kind == CourseKind.fxkc) &&
      openGroups.any((g) => g.nature == '必修' || g.name == '必修');
  // Only confirmed selections with a known category are useful for planning.
  // A filed volunteer, an attached experiment or an audit total isn't credit
  // earned in that category. Never change the reported gap displayed above.
  final pending = <PublicCreditGap, double>{};
  final counted = <String>{};
  final taken = _Taken();
  for (final grade in grades) {
    if (grade.passed) taken.add(grade.courseCode, grade.courseName);
  }
  for (final tc in selected) {
    taken.add(tc.courseNumber, tc.courseName, tc.teachingClassId);
    if (volunteerRound ||
        tc.isTestClass ||
        tc.courseNumber.isEmpty ||
        tc.publicCourseType.isEmpty ||
        tc.chooseVolunteer.isNotEmpty) {
      continue;
    }
    final req = requirements.lookup(tc.publicCourseType);
    final credit = double.tryParse(tc.credit);
    if (req != null &&
        credit != null &&
        credit.isFinite &&
        credit > 0 &&
        counted.add(tc.courseNumber)) {
      pending[req] = (pending[req] ?? 0) + credit;
    }
  }
  for (final row in rows) {
    if (row.isHeld) taken.add(row.courseNumber, row.courseName);
  }
  final results = <CourseSuggestion>[];
  final seen = <String>{};
  for (final row in rows) {
    if (row.isHeld) continue;
    for (final tc in row.teachingClasses) {
      if (tc.teachingClassId.isEmpty ||
          tc.isTestClass ||
          tc.isHeld ||
          tc.isConflict ||
          tc.conflictDesc.isNotEmpty ||
          (tc.electiveBatchCode.isNotEmpty &&
              tc.electiveBatchCode != batchCode) ||
          const {'0', 'false'}.contains('${tc.raw['canSelect']}') ||
          taken.contains(row, tc)) {
        continue;
      }
      final seats = availableSeats(tc, volunteerRound: volunteerRound);
      final credit = double.tryParse(
        tc.credit.isEmpty ? row.credit : tc.credit,
      );
      if (seats == 0 || credit == null || !credit.isFinite || credit <= 0) {
        continue;
      }
      final category = tc.publicCourseType.isNotEmpty
          ? tc.publicCourseType
          : (!row.raw.containsKey('teachingClassID')
                ? '${row.raw['publicCourseTypeName'] ?? ''}'.trim()
                : '');
      final groupCode = '${tc.raw['courseGroupCode'] ?? ''}'.trim();
      final type = '${tc.raw['courseTypeName'] ?? ''}'.trim();
      final nature = '${tc.raw['courseNatureName'] ?? row.courseNatureName}'
          .trim();
      final group =
          byId[groupCode] ??
          byName.lookup(category.isNotEmpty ? category : type);
      double? gap;
      String reason;
      if (category.isNotEmpty &&
          kind != CourseKind.fxkc &&
          publicGaps.isNotEmpty) {
        final requirement = requirements.lookup(category);
        if (requirement == null) continue;
        final inProgress = pending[requirement] ?? 0;
        if ((requirement.missing ?? 0) <= inProgress + 1e-8 ||
            (requirement.room != null &&
                credit + inProgress > requirement.room! + 1e-8)) {
          continue;
        }
        gap = requirement.missing;
        reason = '通识 · ${requirement.requirement.category}';
      } else if (group != null &&
          ((groupCode.isNotEmpty && groupCode == group.id) ||
              !const {'必修', '选修', '任选', '限选'}.contains(group.name))) {
        if (!openGroups.contains(group) ||
            (group.nature.isNotEmpty &&
                nature.isNotEmpty &&
                group.nature != nature)) {
          continue;
        }
        gap = group.missing;
        reason = '课组 · ${group.name}';
      } else if (checkCompulsory && category.isEmpty && nature == '必修') {
        reason = '方案内必修备选 · 仅性质相符，课组待核对';
      } else {
        continue;
      }
      if (!seen.add(tc.teachingClassId)) continue;
      results.add(
        CourseSuggestion(
          row: row,
          teachingClass: tc,
          reason: reason,
          gap: gap,
          credit: credit,
          seats: seats,
          conflictChecked: const {
            '0',
            'false',
          }.contains('${tc.raw['isConflict']}'),
        ),
      );
    }
  }
  return results..sort(CourseSuggestion._compare);
}
