/// Ad-hoc macOS updates can invalidate each legacy Keychain ACL separately.
/// Unlock one installation key once per run. Bind each encrypted record to its
/// original account and purpose; no credentials go into plain preferences.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MacCredentialVault {
  MacCredentialVault(this._prefs, this._keychain);

  final SharedPreferences _prefs;
  final FlutterSecureStorage _keychain;
  static const _master = 'cn.edu.nwafu.nwafuBksxk.vault.v1';
  final _random = Random.secure();
  Future<KeyParameter>? _unlock;
  Future<void> _pending = Future.value();
  bool _legacyDenied = false;

  // A failed unlock stays failed until restart. Concurrent startup requests
  // must not each display a password prompt or replace an inaccessible key.
  Future<KeyParameter> _key() => _unlock ??= _open();

  Uint8List _bytes(int count) => Uint8List.fromList(
    List.generate(count, (_) => _random.nextInt(256), growable: false),
  );

  Future<KeyParameter> _open() async {
    final encoded = await _keychain.read(key: _master);
    if (encoded != null) {
      final key = base64Decode(encoded);
      if (key.length != 32) throw const FormatException('无效的本机密钥');
      return KeyParameter(key);
    }
    if (_prefs.getKeys().any(
      (k) => k.startsWith('$_master:') && _prefs.getString(k) != '',
    )) {
      throw StateError('本机密钥不可用，未覆盖已保存的凭据');
    }
    final key = _bytes(32);
    await _keychain.write(key: _master, value: base64Encode(key));
    return KeyParameter(key);
  }

  Future<T> _serial<T>(Future<T> Function() op) {
    final result = _pending.then((_) => op());
    _pending = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Uint8List> _crypt(
    String record,
    Uint8List nonce,
    Uint8List input, {
    required bool encrypt,
  }) async {
    final params = AEADParameters(
      await _key(),
      128,
      nonce,
      utf8.encode(record),
    );
    return (GCMBlockCipher(AESEngine())..init(encrypt, params)).process(input);
  }

  Future<void> _seal(String record, String value) async {
    final nonce = _bytes(12);
    final sealed = await _crypt(
      record,
      nonce,
      utf8.encode(value),
      encrypt: true,
    );
    final bytes = Uint8List(nonce.length + sealed.length)
      ..setAll(0, nonce)
      ..setAll(nonce.length, sealed);
    final saved = await _prefs.setString(record, base64Encode(bytes));
    if (!saved) throw StateError('无法保存加密凭据');
  }

  Future<String?> read(String key) => _serial(() async {
    final record = '$_master:$key';
    final encoded = _prefs.getString(record);
    if (encoded != null) {
      if (encoded.isEmpty) return null;
      final bytes = base64Decode(encoded);
      if (bytes.length < 28) throw const FormatException('加密凭据不完整');
      return utf8.decode(
        await _crypt(
          record,
          Uint8List.sublistView(bytes, 0, 12),
          Uint8List.sublistView(bytes, 12),
          encrypt: false,
        ),
      );
    }
    // Migrate only the requested item. Never enumerate the user's Keychain.
    if (_legacyDenied) throw StateError('本次运行已停止读取旧钥匙串');
    String? legacy;
    try {
      legacy = await _keychain.read(key: key);
    } catch (_) {
      _legacyDenied = true;
      rethrow;
    }
    if (legacy != null) {
      await _seal(record, legacy);
      await _keychain.delete(key: key);
    }
    return legacy;
  });

  Future<void> write(String key, String? value) => _serial(() async {
    final record = '$_master:$key';
    final first = !_prefs.containsKey(record);
    if (value == null) {
      // A tombstone prevents re-import after logout even if macOS refuses
      // deletion of a legacy item.
      if (!await _prefs.setString(record, '')) throw StateError('未能清除凭据');
    } else {
      await _seal(record, value);
    }
    if (first && await _keychain.containsKey(key: key)) {
      await _keychain.delete(key: key);
    }
  });
}
