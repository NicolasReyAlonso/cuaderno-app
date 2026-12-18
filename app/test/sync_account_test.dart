import 'dart:convert';

import 'package:cuaderno/core/api.dart';
import 'package:cuaderno/core/local/local_db.dart';
import 'package:cuaderno/core/local/sync_api.dart';
import 'package:cuaderno/core/local/sync_controller.dart';
import 'package:cuaderno/core/local/sync_engine.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryTokens extends TokenStore {
  _MemoryTokens(this.token);
  String? token;

  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String t) async => token = t;
  @override
  Future<void> clear() async => token = null;
}

/// Servidor vacío que apunta lo que recibe.
class _Server implements SyncApi {
  final pushed = <String>[];

  @override
  Future<PullPage> pull(int since) async => const PullPage(1, false, []);
  @override
  Future<Map<String, dynamic>?> reference(String? knownHash) async => null;
  @override
  Future<List<PushResult>> push(List<OutboxOp> ops) async {
    pushed.addAll([for (final o in ops) o.recordId]);
    return [for (final o in ops) PushResult(o.opId, 'applied', version: 1)];
  }
}

/// Un JWT como los del servidor (la firma no se comprueba en la app).
String _jwt(String sub) {
  String part(Map<String, dynamic> j) => base64Url.encode(utf8.encode(jsonEncode(j))).replaceAll('=', '');
  return '${part({'alg': 'HS256', 'typ': 'JWT'})}.${part({'sub': sub, 'exp': 1999999999})}.firma';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late LocalDb db;
  late _Server server;
  late _MemoryTokens tokens;
  late ProviderContainer c;

  setUp(() async {
    db = LocalDb(NativeDatabase.memory());
    server = _Server();
    tokens = _MemoryTokens(null);
    c = ProviderContainer(overrides: [
      localDbProvider.overrideWithValue(db),
      tokenStoreProvider.overrideWithValue(tokens),
      syncEngineProvider.overrideWith((ref) => SyncEngine(db, server)),
    ]);
    // La cuenta A usó el dispositivo y dejó un peso sin enviar
    await db.setMeta('user_id', 'cuenta-a');
    await c.read(syncEngineProvider).put('body_entry', '2026-12-01', {'date': '2026-12-01', 'weight_kg': 97.4});
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  test('tokenSubject lee la cuenta del token sin servidor', () {
    expect(tokenSubject(_jwt('7f9c0e1a-0000-4000-8000-000000000001')), '7f9c0e1a-0000-4000-8000-000000000001');
    expect(tokenSubject('no-es-un-jwt'), isNull);
    expect(tokenSubject('a.%%%.c'), isNull);
  });

  test('al entrar con otra cuenta, lo pendiente de la anterior no se envía y la base se vacía', () async {
    tokens.token = _jwt('cuenta-b');
    await c.read(syncControllerProvider.notifier).syncNow();

    expect(server.pushed, isEmpty);
    expect(await db.select(db.outbox).get(), isEmpty);
    expect(await db.record('body_entry', '2026-12-01'), isNull);
    expect(await db.readMeta('user_id'), 'cuenta-b');
    expect(c.read(syncControllerProvider).online, true);
  });

  test('con la misma cuenta, lo pendiente se envía', () async {
    tokens.token = _jwt('cuenta-a');
    await c.read(syncControllerProvider.notifier).syncNow();

    expect(server.pushed, ['2026-12-01']);
    expect(await db.readMeta('user_id'), 'cuenta-a');
  });

  test('un token ilegible no sincroniza: no se sabe de qué cuenta es', () async {
    tokens.token = 'no-es-un-jwt';
    await c.read(syncControllerProvider.notifier).syncNow();

    expect(server.pushed, isEmpty);
    expect((await db.select(db.outbox).get()).length, 1);
    expect(c.read(syncControllerProvider).error, startsWith('No se reconoce tu sesión'));
  });
}
