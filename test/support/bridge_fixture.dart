// EduProtocol supplies the transport; only web tests require DOM markers.
export 'bridge_fixture_native.dart'
    if (dart.library.js_interop) 'bridge_fixture_web.dart';
