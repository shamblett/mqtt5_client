import 'dart:async';
import 'dart:io';

import 'package:mqtt5_client/mqtt5_server_client.dart';

/// Minimal MQTT 5 broker: answers CONNECT and PINGREQ, counts connections.
class Broker {
  final ServerSocket server;
  final sockets = <Socket>[];
  int connections = 0;
  int connectPackets = 0;
  Broker(this.server) {
    server.listen((socket) {
      connections++;
      sockets.add(socket);
      socket.listen(
        (bytes) {
          final type = bytes[0] >> 4;
          if (type == 1) {
            connectPackets++;
            socket.add([0x20, 3, 0, 0, 0]);
          } else if (type == 12) {
            socket.add([0xd0, 0]);
          }
        },
        onError: (_) {},
        onDone: () {},
      );
    });
  }
  static Future<Broker> start(int port) async =>
      Broker(await ServerSocket.bind(InternetAddress.loopbackIPv4, port));
  Future<void> stop() async {
    await server.close();
    for (final s in sockets) {
      s.destroy();
    }
  }
}

Future<void> main() async {
  var broker = await Broker.start(0);
  final port = broker.server.port;
  final client = MqttServerClient.withPort('127.0.0.1', 'repro-client', port)
    ..keepAlivePeriod = 5
    ..autoReconnect = true
    ..onAutoReconnect = (() {
      print('${DateTime.now()} onAutoReconnect');
    })
    ..onDisconnected = (() {
      print('${DateTime.now()} onDisconnected');
    });
  await client.connect();
  print('${DateTime.now()} connected: ${client.connectionStatus!.state}');

  // The link drops: the client starts its auto-reconnect sequence.
  await broker.stop();
  await Future<void>.delayed(const Duration(seconds: 1));

  // The application gives up on this client.
  client.disconnect();
  print(
    '${DateTime.now()} disconnect() called, state: ${client.connectionStatus!.state}',
  );

  // The broker comes back on the same port.
  broker = await Broker.start(port);
  await Future<void>.delayed(const Duration(seconds: 30));
  print(
    '${DateTime.now()} after disconnect(): ${broker.connections} TCP connections, '
    '${broker.connectPackets} CONNECT packets received by the broker',
  );
  exit(0);
}
