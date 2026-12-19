/*
 * Package : mqtt5_client
 * Author : S. Hamblett <steve.hamblett@linux.com>
 * Date   : 10/05/2020
 * Copyright :  S.Hamblett
 */

part of '../../../mqtt5_server_client.dart';

/// Connection handler that performs server based connections and disconnections
/// to the hostname in a synchronous manner.
class MqttSynchronousServerConnectionHandler
    extends MqttServerConnectionHandler {
  /// Initializes a new instance of the SynchronousMqttConnectionHandler class.
  MqttSynchronousServerConnectionHandler(
    clientEventBus, {
    required int super.maxConnectionAttempts,
    required super.socketOptions,
    required socketTimeout,
  }) : super(clientEventBus, socketTimeout: socketTimeout) {
    this.clientEventBus = clientEventBus;
    connectTimer = socketTimeout == null
        ? MqttCancellableAsyncSleep(
            MqttConstants.defaultConnectionAttemptTimeoutPeriod,
          )
        : MqttCancellableAsyncSleep(
            MqttConstants.disabledConnectionAttemptTimeoutPeriod,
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
      'MqttSynchronousServerConnectionHandler::internalConnect entered',
    );
    authenticationRequested = connectMessage!.authenticationRequested;
    if (authenticationRequested!) {
      MqttLogger.log(
        'MqttSynchronousServerConnectionHandler::internalConnect - authentication requested',
      );
    }
    do {
      if (cancelled) {
        connectionStatus.state = MqttConnectionState.disconnected;
        break;
      }
      // Initiate the connection
      MqttLogger.log(
        'MqttSynchronousServerConnectionHandler::internalConnect - '
        'initiating connection try $connectionAttempts, auto reconnect in progress $autoReconnectInProgress',
      );
      connectionStatus.state = MqttConnectionState.connecting;
      // Don't reallocate the connection if this is an auto reconnect
      if (!autoReconnectInProgress!) {
        if (useWebSocket) {
          if (useAlternateWebSocketImplementation) {
            MqttLogger.log(
              'MqttSynchronousServerConnectionHandler::internalConnect - '
              'alternate websocket implementation selected',
            );
            connection = MqttServerWs2Connection(
              securityContext,
              clientEventBus,
              socketOptions,
              socketTimeout,
            );
          } else {
            MqttLogger.log(
              'MqttSynchronousServerConnectionHandler::internalConnect - '
              'websocket selected',
            );
            connection = MqttServerWsConnection(
              clientEventBus,
              socketOptions,
              socketTimeout,
            );
          }
          if (websocketProtocols != null) {
            connection.protocols = websocketProtocols;
          }
          connection.onBadCertificate = onBadCertificate;
        } else if (secure) {
          MqttLogger.log(
            'MqttSynchronousServerConnectionHandler::internalConnect - '
            'secure selected',
          );
          connection = MqttServerSecureConnection(
            securityContext,
            clientEventBus,
            onBadCertificate,
            socketOptions,
            socketTimeout,
          );
        } else {
          MqttLogger.log(
            'MqttSynchronousServerConnectionHandler::internalConnect - '
            'insecure TCP selected',
          );
          connection = MqttServerNormalConnection(
            clientEventBus,
            socketOptions,
            socketTimeout,
          );
        }
        connection.onDisconnected = onDisconnected;
        connection.randomizeServerAddresses = randomizeServerAddresses;
      }

      // Connect
      try {
        if (!autoReconnectInProgress!) {
          MqttLogger.log(
            'MqttSynchronousServerConnectionHandler::internalConnect - calling connect',
          );
          await connection.connect(hostname, port);
        } else {
          MqttLogger.log(
            'MqttSynchronousServerConnectionHandler::internalConnect - calling connectAuto',
          );
          await connection.connectAuto(hostname, port);
        }
      } on Exception {
        // Ignore exceptions in an auto reconnect sequence
        if (autoReconnectInProgress! || cancelled) {
          MqttLogger.log(
            'MqttSynchronousServerConnectionHandler::internalConnect'
            ' exception thrown during auto reconnect - ignoring',
          );
        } else {
          rethrow;
        }
      }
      if (cancelled) {
        MqttLogger.log(
          'MqttSynchronousServerConnectionHandler::internalConnect - '
          'connect cancelled, aborting',
        );
        connection?.onDisconnected = null;
        connection?.disconnect(auto: true);
        connectionStatus.state = MqttConnectionState.disconnected;
        break;
      }
      MqttLogger.log(
        'MqttSynchronousServerConnectionHandler::internalConnect - '
        'connection complete',
      );
      // Transmit the required connection message to the broker.
      MqttLogger.log(
        'MqttSynchronousServerConnectionHandler::internalConnect '
        'sending connect message',
      );
      sendMessage(connectMessage);
      MqttLogger.log(
        'MqttSynchronousServerConnectionHandler::internalConnect - '
        'pre sleep, state = $connectionStatus',
      );
      // We're the sync connection handler so we need to wait for the
      // brokers acknowledgement of the connection.
      await connectTimer.sleep();
      if (cancelled) {
        connection?.onDisconnected = null;
        connection?.disconnect(auto: true);
        connectionStatus.state = MqttConnectionState.disconnected;
        break;
      }
      connectionAttempts++;
      // If we are authenticating we must keep waiting for the connect
      // acknowledgement to indicate the end of the authentication sequence.
      if (authenticationRequested!) {
        do {
          if (cancelled) {
            break;
          }
          MqttLogger.log(
            'MqttSynchronousServerConnectionHandler::internalConnect - awaiting end of authentication sequence',
          );
          connectTimer = MqttCancellableAsyncSleep(
            MqttConstants.millisecondsMultiplier,
          );
          await connectTimer.sleep();
        } while (connectionStatus.state != MqttConnectionState.connected &&
            !cancelled);
        if (cancelled) {
          connection?.onDisconnected = null;
          connection?.disconnect(auto: true);
          connectionStatus.state = MqttConnectionState.disconnected;
          break;
        }
      }
      MqttLogger.log(
        'MqttSynchronousServerConnectionHandler::internalConnect - '
        'post sleep, state = $connectionStatus',
      );
      if (connectionStatus.state != MqttConnectionState.connected) {
        if (!autoReconnectInProgress! && !cancelled) {
          MqttLogger.log(
            'MqttSynchronousMqttServerConnectionHandler::internalConnect failed, attempt $connectionAttempts',
          );
          if (onFailedConnectionAttempt != null) {
            MqttLogger.log(
              'MqttSynchronousMqttServerConnectionHandler::calling onFailedConnectionAttempt',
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
          'MqttSynchronousServerConnectionHandler::internalConnect failed',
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
      'MqttSynchronousServerConnectionHandler::internalConnect '
      'exited with state $connectionStatus',
    );
    if (!cancelled) {
      initialConnectionComplete = true;
    }
    return connectionStatus;
  }
}
