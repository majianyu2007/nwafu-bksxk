import 'models.dart';

final _separators = RegExp(r'[\s‐‑–—-]');
final _isbnPattern = RegExp(r'^(?:\d{9}[\dX]|\d{13})$');
String _compact(String text) => text.replaceAll(_separators, '').toUpperCase();

/// A shared edition is listed once, even when multiple courses use it.
class BookEntry {
  BookEntry._(this.book);
  final TextbookOption book;
  final courses = <String>{};
  bool ordered = false;

  String get title => book.bookName.isNotEmpty ? book.bookName : '未提供书名';
  String get description => [
    if (book.author.isNotEmpty) book.author,
    if (book.press.isNotEmpty) book.press,
    if (book.isbn.isNotEmpty) 'ISBN ${book.isbn}',
  ].join(' · ');

  bool matches(String query) {
    final term = _compact(query);
    return _compact(book.bookName).contains(term) ||
        _compact(book.author).contains(term) ||
        _compact(book.isbn).contains(term) ||
        _compact(book.press).contains(term) ||
        courses.any((course) => _compact(course).contains(term));
  }

  static List<BookEntry> group(
    Iterable<(TeachingClass, List<TextbookOption>)> rows,
  ) {
    final entries = <String, BookEntry>{};
    for (final (course, books) in rows) {
      for (final book in books) {
        final isbn = _compact(book.isbn);
        final key = _isbnPattern.hasMatch(isbn)
            ? 'isbn:$isbn'
            : book.bookCode.isNotEmpty
            ? 'code:${book.bookCode}'
            : 'row:${entries.length}';
        final entry = entries.putIfAbsent(key, () => BookEntry._(book));
        entry.courses.add(course.courseName);
        entry.ordered |= book.ordered;
      }
    }
    return entries.values.toList();
  }
}

String bibliography(Iterable<BookEntry> books) => books
    .map(
      (e) => [
        '《${e.title}》',
        if (e.description.isNotEmpty) e.description,
        e.courses.join('、'),
      ].join(' · '),
    )
    .join('\n');

final _formula = RegExp(r'^[\s\uFEFF]*[=+@\-]');
String _cell(String value) {
  // Quoting alone doesn't keep spreadsheet apps from executing formulas.
  final text = value.contains(_formula) ? "'$value" : value;
  return '"${text.replaceAll('"', '""')}"';
}

String textbooksCsv(Iterable<BookEntry> books) {
  final csv = StringBuffer('\uFEFF书名,作者,ISBN,出版社,课程,已订购\r\n');
  for (final e in books) {
    csv.write(
      [
        e.book.bookName,
        e.book.author,
        e.book.isbn,
        e.book.press,
        e.courses.join('、'),
        e.ordered ? '是' : '否',
      ].map(_cell).join(','),
    );
    csv.write('\r\n');
  }
  return csv.toString();
}
