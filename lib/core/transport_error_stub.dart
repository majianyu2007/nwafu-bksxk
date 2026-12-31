// Browsers report transport errors through Dio, not dart:io exceptions.
bool isConnectionFailure(Object? cause) => false;
bool isTlsFailure(Object? cause) => false;
