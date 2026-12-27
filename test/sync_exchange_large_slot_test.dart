import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/sync/sync_document.dart';
import 'package:fqapp/services/sync/sync_transport.dart';

const _device = '11111111111111111111111111111111';

class _Transport implements SyncTransport {
  // Like a live HTTP connection, this cannot cross an isolate boundary.
  final _port = ReceivePort();
  final files = <String, Uint8List>{};
  String? interrupted;

  @override
  Future<void> prepare() async {}

  @override
  Future<List<String>> list() async => files.keys.toList();

  @override
  Future<Uint8List?> read(String name) async {
    if (name == interrupted) throw const SyncFailure('disconnected');
    return files[name];
  }

  @override
  Future<void> write(String name, Uint8List bytes) async {
    files[name] = bytes;
  }

  @override
  void close() => _port.close();
}

void main() {
  final document = SyncDocument();
  for (var i = 0; i < 800; i++) {
    document.change(
      'h|book|$i',
      {'kind': 'book', 'id': '$i', 'time': 1000 + i, 'textOffset': i * 100},
      actor: _device,
      wall: 1000 + i,
    );
  }
  final latest = SyncSlot(_device, 2, document);
  final previous = SyncSlot(_device, 1, SyncDocument());
  final encoded = latest.encode();
  final truncated = Uint8List.sublistView(encoded, 0, encoded.length - 5);
  late _Transport transport;
  late SyncExchange exchange;

  setUp(() {
    expect(truncated.length, greaterThan(64 * 1024));
    transport = _Transport();
    transport.files[previous.filename] = previous.encode();
    transport.files[latest.filename] = encoded;
    exchange = SyncExchange(transport);
  });
  tearDown(() => transport.close());

  test('large slot retains progress and wins over the older slot', () async {
    final slots = await exchange.readAll();
    final current = slots[_device]!;
    expect(current.sequence, 2);
    expect(current.document.records.length, 800);
    expect(current.document.visible['h|book|799']?['textOffset'], 79900);
  });

  test('a truncated large slot needs a valid fallback', () async {
    transport.files[latest.filename] = truncated;
    expect((await exchange.readAll())[_device]?.sequence, 1);
    transport.files[previous.filename] = truncated;
    await expectLater(exchange.readAll(), throwsA(isA<SyncFailure>()));
  });

  test('the background decoder checks the slot identity', () async {
    transport.files[latest.filename] = SyncSlot(_device, 3, document).encode();
    expect((await exchange.readAll())[_device]?.sequence, 1);
  });

  test('a connection failure is not mistaken for an invalid file', () async {
    transport.interrupted = latest.filename;
    await expectLater(
      exchange.readAll(),
      throwsA(
        isA<SyncFailure>().having((e) => e.message, 'message', 'disconnected'),
      ),
    );
    transport.interrupted = null;
    expect((await exchange.readAll())[_device]?.sequence, 2);
  });
}
