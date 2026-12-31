import 'dart:io';

bool isConnectionFailure(Object? cause) =>
    cause is SocketException || cause is HttpException;

bool isTlsFailure(Object? cause) => cause is TlsException;
