import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nwafu_bksxk/data/mac_credential_vault.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Keychain implements FlutterSecureStorage {
  final entries = <String, String>{};
  final reads = <String>[];
  bool denied = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final key = invocation.namedArguments[#key] as String;
    switch (invocation.memberName) {
      case #read:
        reads.add(key);
        if (denied) return Future<String?>.error(StateError('denied'));
        return Future<String?>.value(entries[key]);
      case #containsKey:
        return Future<bool>.value(entries.containsKey(key));
      case #write:
        entries[key] = invocation.namedArguments[#value] as String;
        return Future<void>.value();
      case #delete:
        entries.remove(key);
        return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

void main() {
  late SharedPreferences prefs;
  late _Keychain keychain;
  late MacCredentialVault vault;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    keychain = _Keychain();
    vault = MacCredentialVault(prefs, keychain);
  });

  test(
    'one unlock across concurrent password and session reads after update',
    () async {
      const records = [
        'pw::A',
        'pw::B',
        'edu::cookie',
        'edu::passkey',
        'edu::otp',
      ];
      for (final key in records) {
        keychain.entries[key] = 'secret-$key';
        expect(await vault.read(key), 'secret-$key');
        expect(keychain.entries.containsKey(key), isFalse);
      }
      expect(keychain.entries, hasLength(1));
      for (final k in prefs.getKeys()) {
        expect(prefs.getString(k), isNot(contains('secret-')));
      }
      keychain.reads.clear();
      final updated = MacCredentialVault(prefs, keychain);
      expect(await Future.wait(records.map(updated.read)), [
        for (final k in records) 'secret-$k',
      ]);
      await updated.write(records.first, 'changed');
      await updated.write(records.last, null);
      expect(await updated.read(records.last), isNull);
      expect(await updated.read(records.first), 'changed');
      expect(keychain.reads, hasLength(1));
    },
  );

  test(
    'denied access is not repeatedly prompted and cannot replace existing keys',
    () async {
      await vault.write('a', 'secret');
      await vault.write('b', 'other');
      final updated = MacCredentialVault(prefs, keychain);
      keychain.reads.clear();
      keychain.denied = true;
      await expectLater(updated.read('a'), throwsStateError);
      await expectLater(updated.read('b'), throwsStateError);
      await expectLater(updated.write('a', 'new'), throwsStateError);
      expect(keychain.reads, hasLength(1));
      keychain.denied = false;
      expect(await MacCredentialVault(prefs, keychain).read('a'), 'secret');
    },
  );

  test('wrong account ciphertext and a missing key both fail closed', () async {
    await vault.write('a', 'first');
    await vault.write('b', 'second');
    final a = prefs.getKeys().singleWhere((k) => k.endsWith(':a'));
    final b = prefs.getKeys().singleWhere((k) => k.endsWith(':b'));
    await prefs.setString(a, prefs.getString(b)!);
    await expectLater(vault.read('a'), throwsA(anything));
    keychain.entries.clear();
    await expectLater(
      MacCredentialVault(prefs, keychain).read('b'),
      throwsStateError,
    );
    expect(keychain.entries, isEmpty);
  });
}
