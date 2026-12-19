/*
 * Package : mqtt5_client
 * Author : S. Hamblett <steve.hamblett@linux.com>
 * Date   : 19/12/2026
 * Copyright :  S.Hamblett
 */

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:mqtt5_client/mqtt5_client.dart';
import 'package:mqtt5_client/mqtt5_server_client.dart';
import 'package:test/test.dart';
import 'package:typed_data/typed_buffers.dart';

import 'support/mqtt_client_mock_socket.dart';

/// Minimal MQTT 5 broker for testing reconnect cancellation: answers CONNECT
/// and PINGREQ and counts accepted TCP connections and CONNECT packets.
class _MinimalBroker {
  final ServerSocket server;
  final sockets = <Socket>[];
  int connections = 0;
  int connectPackets = 0;

  _MinimalBroker(this.server) {
    server.listen((socket) {
      connections++;
      sockets.add(socket);
      socket.listen(
        (bytes) {
          if (bytes.isEmpty) return;
          final type = bytes[0] >> 4;
          if (type == 1) {
            connectPackets++;
            socket.add([0x20, 3, 0, 0, 0]);
          } else if (type == 12) {
            socket.add([0xd0, 0]);
          }
        },
        onError: (Object _) {},
        onDone: () {},
      );
      socket.done.ignore();
    });
  }

  static Future<_MinimalBroker> start(int port) async => _MinimalBroker(
    await ServerSocket.bind(InternetAddress.loopbackIPv4, port, shared: true),
  );

  Future<void> stop() async {
    await server.close();
    for (final s in sockets) {
      s.destroy();
    }
    sockets.clear();
  }
}

class _ControllableSocket extends MockSocket {
  void Function(Uint8List event)? onDataFunc;
  void Function()? onDoneFunc;
  bool destroyed = false;
  final bool autoAckConnect;
  bool _acked = false;

  _ControllableSocket({required this.autoAckConnect});

  @override
  void add(List<int> data) {
    mockBytes.addAll(data);
    if (autoAckConnect && !_acked) {
      _acked = true;
      final ack = MqttConnectAckMessage()
        ..withReasonCode(MqttConnectReasonCode.success);
      final buff = Uint8Buffer();
      final ms = MqttByteBuffer(buff);
      ack.writeTo(ms);
      ms.seek(0);
      onDataFunc?.call(Uint8List.fromList(ms.buffer!.toList()));
    }
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    onDataFunc = onData;
    onDoneFunc = onDone;
    return outgoing;
  }

  @override
  void destroy() {
    destroyed = true;
  }
}

void main() {
  group('Disconnect during auto-reconnect (Issue 213)', () {
    test(
      'disconnect() during auto-reconnect stops reconnection attempts',
      () async {
        var broker = await _MinimalBroker.start(0);
        final port = broker.server.port;
        addTearDown(() async => broker.stop());

        final autoReconnecting = Completer<void>();
        var disconnectedCount = 0;

        final client =
            MqttServerClient.withPort('127.0.0.1', 'repro-client', port)
              ..keepAlivePeriod = 5
              ..autoReconnect = true
              ..onAutoReconnect = () {
                if (!autoReconnecting.isCompleted) {
                  autoReconnecting.complete();
                }
              }
              ..onDisconnected = () {
                disconnectedCount++;
              };

        await client.connect();
        expect(client.connectionStatus!.state, MqttConnectionState.connected);
        expect(broker.connections, 1);
        expect(broker.connectPackets, 1);

        // Drop the broker so the client enters its auto-reconnect sequence.
        await broker.stop();
        await autoReconnecting.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 250));

        // Application cancels reconnection via disconnect().
        client.disconnect();
        expect(
          client.connectionStatus!.state,
          MqttConnectionState.disconnected,
        );
        expect(
          client.connectionStatus!.disconnectionOrigin,
          MqttDisconnectionOrigin.solicited,
        );
        expect(disconnectedCount, 1);

        // Bring the broker back on the same port and wait past the 5s retry window.
        broker = await _MinimalBroker.start(port);
        await Future<void>.delayed(const Duration(seconds: 7));

        expect(broker.connections, 0);
        expect(broker.connectPackets, 0);

        // Reconnecting afterwards with the same client works cleanly.
        await client.connect();
        expect(client.connectionStatus!.state, MqttConnectionState.connected);
        expect(broker.connections, 1);
        expect(broker.connectPackets, 1);
        client.disconnect();
      },
    );

    test('disconnect() inside onAutoReconnect callback prevents any reconnect attempt', () async {
      var broker = await _MinimalBroker.start(0);
      final port = broker.server.port;
      addTearDown(() async => broker.stop());

      final disconnected = Completer<void>();
      late final MqttServerClient client;
      client = MqttServerClient.withPort('127.0.0.1', 'repro-cb', port)
        ..keepAlivePeriod = 5
        ..autoReconnect = true
        ..onAutoReconnect = () {
          client.disconnect();
        }
        ..onDisconnected = () {
          if (!disconnected.isCompleted) {
            disconnected.complete();
          }
        };

      await client.connect();
      expect(client.connectionStatus!.state, MqttConnectionState.connected);

      await broker.stop();
      broker = await _MinimalBroker.start(port);

      await disconnected.future.timeout(const Duration(seconds: 5));
      expect(client.connectionStatus!.state, MqttConnectionState.disconnected);

      await Future<void>.delayed(const Duration(seconds: 6));
      expect(broker.connections, 0);
      expect(broker.connectPackets, 0);
    });

    test('disconnect() while connectAuto socket is in flight closes socket without sending CONNECT', () async {
      late _ControllableSocket initialSocket;
      final inFlightConnect = Completer<Socket>();
      final connectAutoStarted = Completer<void>();
      final lateSocket = _ControllableSocket(autoAckConnect: false);
      var connectCount = 0;

      await IOOverrides.runZoned(
        () async {
          final client = MqttServerClient('localhost', 'inflight-client')
            ..autoReconnect = true;

          await client.connect();
          expect(client.connectionStatus!.state, MqttConnectionState.connected);

          // Simulate link drop so auto-reconnect calls connectAuto.
          initialSocket.onDoneFunc!();
          await connectAutoStarted.future.timeout(const Duration(seconds: 5));

          // Disconnect while Socket.connect inside connectAuto is still pending.
          client.disconnect();
          expect(
            client.connectionStatus!.state,
            MqttConnectionState.disconnected,
          );

          // Now the pending TCP handshake finishes; it must be closed without CONNECT.
          inFlightConnect.complete(lateSocket);
          await Future<void>.delayed(const Duration(milliseconds: 100));

          expect(lateSocket.mockBytes, isEmpty);
          expect(lateSocket.destroyed, isTrue);
          expect(connectCount, 2);
        },
        socketConnect:
            (
              dynamic host,
              int port, {
              dynamic sourceAddress,
              int sourcePort = 0,
              Duration? timeout,
            }) {
              connectCount++;
              if (connectCount == 1) {
                initialSocket = _ControllableSocket(autoAckConnect: true);
                return Future<Socket>.value(initialSocket);
              }
              if (!connectAutoStarted.isCompleted) {
                connectAutoStarted.complete();
              }
              return inFlightConnect.future;
            },
      );
    });

    test('disconnect() while connectAuto is in flight handles subsequent SocketException cleanly', () async {
      final uncaughtErrors = <Object>[];
      final done = Completer<void>();

      runZonedGuarded(() async {
        late _ControllableSocket initialSocket;
        final inFlightConnect = Completer<Socket>();
        final connectAutoStarted = Completer<void>();
        var connectCount = 0;

        await IOOverrides.runZoned(
          () async {
            final client = MqttServerClient('localhost', 'inflight-err')
              ..autoReconnect = true;

            await client.connect();
            initialSocket.onDoneFunc!();
            await connectAutoStarted.future.timeout(const Duration(seconds: 5));

            client.disconnect();
            inFlightConnect.completeError(
              const SocketException('Connection refused'),
            );
            await Future<void>.delayed(const Duration(milliseconds: 100));
            done.complete();
          },
          socketConnect:
              (
                dynamic host,
                int port, {
                dynamic sourceAddress,
                int sourcePort = 0,
                Duration? timeout,
              }) {
                connectCount++;
                if (connectCount == 1) {
                  initialSocket = _ControllableSocket(autoAckConnect: true);
                  return Future<Socket>.value(initialSocket);
                }
                if (!connectAutoStarted.isCompleted) {
                  connectAutoStarted.complete();
                }
                return inFlightConnect.future;
              },
        );
      }, (error, stack) => uncaughtErrors.add(error));

      await done.future.timeout(const Duration(seconds: 5));
      expect(uncaughtErrors, isEmpty);
    });

    test(
      'auto-reconnect still succeeds when disconnect() is not called',
      () async {
        var broker = await _MinimalBroker.start(0);
        final port = broker.server.port;
        addTearDown(() async => broker.stop());

        final autoReconnecting = Completer<void>();
        final autoReconnected = Completer<void>();

        final client = MqttServerClient.withPort('127.0.0.1', 'repro-ok', port)
          ..keepAlivePeriod = 5
          ..autoReconnect = true
          ..onAutoReconnect = () {
            if (!autoReconnecting.isCompleted) {
              autoReconnecting.complete();
            }
          }
          ..onAutoReconnected = () {
            if (!autoReconnected.isCompleted) {
              autoReconnected.complete();
            }
          };

        await client.connect();
        expect(client.connectionStatus!.state, MqttConnectionState.connected);

        await broker.stop();
        await autoReconnecting.future.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 250));

        broker = await _MinimalBroker.start(port);
        await autoReconnected.future.timeout(const Duration(seconds: 10));
        expect(client.connectionStatus!.state, MqttConnectionState.connected);
        expect(broker.connections, 1);
        expect(broker.connectPackets, 1);

        client.disconnect();
        expect(
          client.connectionStatus!.state,
          MqttConnectionState.disconnected,
        );
      },
    );
  });
}
