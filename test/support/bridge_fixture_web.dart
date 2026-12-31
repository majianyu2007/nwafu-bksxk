import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/core/web_env.dart';
import 'package:web/web.dart' as web;

void installBridgeFixture() {
  final root = web.document.documentElement!;
  for (final entry in const {
    'data-bksxk-bridge-ready': 'true',
    'data-bksxk-edu-session-bridge-ready': 'true',
    'data-bksxk-bridge-version': kRecommendedWebBridgeVersion,
  }.entries) {
    final previous = root.getAttribute(entry.key);
    root.setAttribute(entry.key, entry.value);
    addTearDown(() {
      if (previous == null) {
        root.removeAttribute(entry.key);
      } else {
        root.setAttribute(entry.key, previous);
      }
    });
  }
}
