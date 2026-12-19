/*
 * Package : mqtt5_client
 * Author : S. Hamblett <steve.hamblett@linux.com>
 * Date   : 10/05/2020
 * Copyright :  S.Hamblett
 */

part of '../../../mqtt5_browser_client.dart';

/// Connection handler that performs connections and disconnections
/// to the hostname in a synchronous manner.
class MqttSynchronousBrowserConnectionHandler
    extends MqttBrowserConnectionHandler {
  /// Initializes a new instance of the MqttConnectionHandler class.
  MqttSynchronousBrowserConnectionHandler(
    clientEventBus, {
    required super.maxConnectionAttempts,
  }) : super(clientEventBus) {
    this.clientEventBus = clientEventBus;
    connectTimer = MqttCancellableAsyncSleep(
      MqttConstants.defaultConnectionAttemptTimeoutPeriod,
    );
    initialiseListeners();
  }

  /// Synchronously connect to the specific Mqtt Connection.
  @override
  Future<MqttConnectionStatus> internalConnect(
    String? hostname,
    int? port,
    MqttConnectMessage? connectMessage,
  ) async {
    var connectionAttempts = 0;
    MqttLogger.log(
      'MqttSynchronousMqttBrowserConnectionHandler::internalConnect entered',
    );
    do {
      if (cancelled) {
        connectionStatus.state = MqttConnectionState.disconnected;
        break;
      }
      // Initiate the connection
      MqttLogger.log(
        'MqttSynchronousMqttBrowserConnectionHandler::internalConnect - '
        'initiating connection try $connectionAttempts, auto reconnect in progress $autoReconnectInProgress',
      );
      connectionStatus.state = MqttConnectionState.connecting;
      // Don't reallocate the connection if this is an auto reconnect
      if (!autoReconnectInProgress!) {
        connection = MqttBrowserWsConnection(clientEventBus);
        if (websocketProtocols != null) {
          connection.protocols = websocketProtocols;
        }
        connection.onDisconnected = onDisconnected;
      }
      // Connect
      try {
        if (!autoReconnectInProgress!) {
          MqttLogger.log(
            'MqttSynchronousMqttBrowserConnectionHandler::internalConnect - calling connect',
          );
          await connection.connect(hostname, port);
        } else {
          MqttLogger.log(
            'MqttSynchronousMqttBrowserConnectionHandler::internalConnect - calling connectAuto',
          );
          await connection.connectAuto(hostname, port);
        }
      } on Exception {
        // Ignore exceptions in an auto reconnect sequence
        if (autoReconnectInProgress! || cancelled) {
          MqttLogger.log(
            'MqttSynchronousMqttBrowserConnectionHandler::internalConnect'
            ' exception thrown during auto reconnect - ignoring',
          );
        } else {
          rethrow;
        }
      }
      if (cancelled) {
        MqttLogger.log(
          'MqttSynchronousMqttBrowserConnectionHandler::internalConnect - '
          'connect cancelled, aborting',
        );
        connection?.onDisconnected = null;
        connection?.disconnect(auto: true);
        connectionStatus.state = MqttConnectionState.disconnected;
        break;
      }
      MqttLogger.log(
        'MqttSynchronousMqttBrowserConnectionHandler::internalConnect - '
        'connection complete',
      );
      // Transmit the required connection message to the broker.
      MqttLogger.log(
        'MqttSynchronousMqttBrowserConnectionHandler::internalConnect '
        'sending connect message',
      );
      sendMessage(connectMessage!);
      MqttLogger.log(
        'MqttSynchronousMqttBrowserConnectionHandler::internalConnect - '
        'pre sleep, state = $connectionStatus',
      );
      // We're the sync connection handler so we need to wait for the
      // brokers acknowledgement of the connections
      await connectTimer.sleep();
      if (cancelled) {
        connection?.onDisconnected = null;
        connection?.disconnect(auto: true);
        connectionStatus.state = MqttConnectionState.disconnected;
        break;
      }
      connectionAttempts++;
      MqttLogger.log(
        'MqttSynchronousMqttBrowserConnectionHandler::internalConnect - '
        'post sleep, state = $connectionStatus',
      );
      if (connectionStatus.state != MqttConnectionState.connected) {
        if (!autoReconnectInProgress! && !cancelled) {
          MqttLogger.log(
            'MqttSynchronousMqttBrowserConnectionHandler::internalConnect failed, attempt $connectionAttempts',
          );
          if (onFailedConnectionAttempt != null) {
            MqttLogger.log(
              'MqttSynchronousMqttBrowserConnectionHandler::calling onFailedConnectionAttempt',
            );
            onFailedConnectionAttempt!(connectionAttempts);
          }
        }
      }
    } while (connectionStatus.state != MqttConnectionState.connected &&
        !cancelled &&
        connectionAttempts < maxConnectionAttempts!);
    // If we've failed to handshake with the broker, throw an exception.
    if (connectionStatus.state != MqttConnectionState.connected) {
      if (!autoReconnectInProgress! && !cancelled) {
        MqttLogger.log(
          'MqttSynchronousMqttBrowserConnectionHandler::internalConnect failed',
        );
        if (onFailedConnectionAttempt == null) {
          if (connectionStatus.reasonCode == MqttConnectReasonCode.notSet) {
            throw MqttNoConnectionException(
              'The maximum allowed connection attempts '
              '({$maxConnectionAttempts}) were exceeded. '
              'The broker is not responding to the connection request message '
              '(Missing Connection Acknowledgement?',
            );
          } else {
            throw MqttNoConnectionException(
              'The maximum allowed connection attempts '
              '({$maxConnectionAttempts}) were exceeded. '
              'The broker is not responding to the connection request message correctly '
              'The reason code is ${connectionStatus.reasonCode}',
            );
          }
        } else {
          connectionStatus.state = MqttConnectionState.faulted;
        }
      }
    }
    MqttLogger.log(
      'MqttSynchronousMqttBrowserConnectionHandler::internalConnect '
      'exited with state $connectionStatus',
    );
    if (!cancelled) {
      initialConnectionComplete = true;
    }
    return connectionStatus;
  }
}
