import 'dart:async';
import 'dart:io';

import 'package:mqtt5_client/mqtt5_server_client.dart';

/// dart run bin/repro.dart <port> [tcp|tls|ws]
Future<void> main(List<String> args) async {
  final port = int.parse(args[0]);
  final mode = args.length > 1 ? args[1] : 'tcp';

  // If the process is still running after 5 s, connect() did not take it down.
  Timer(const Duration(seconds: 5), () {
    stdout.writeln('process still alive after 5 s');
    exit(0);
  });

  final server = mode == 'ws' ? 'ws://127.0.0.1' : '127.0.0.1';
  final client = MqttServerClient.withPort(server, 'repro', port)
    ..secure = mode == 'tls'
    ..useWebSocket = mode == 'ws'
    ..logging(on: false);

  try {
    await client.connect();
    stdout.writeln(
      'connect() returned, state: ${client.connectionStatus?.state}',
    );
  } catch (e) {
    stdout.writeln('connect() threw ${e.runtimeType}: $e');
  }
}
