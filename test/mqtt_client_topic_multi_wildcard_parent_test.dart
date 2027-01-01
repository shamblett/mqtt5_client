import 'package:mqtt5_client/mqtt5_client.dart';
import 'package:test/test.dart';

void main() {
  test('A trailing multi wildcard also matches the parent level', () {
    for (final (filter, topic, expected) in [
      ('+/#', 'sport', true),
      ('+/+/#', 'sport/tennis', true),
      ('sport/+/#', 'sport/tennis', true),
      ('sport/tennis/+/#', 'sport/tennis/player1', true),
      ('sport/+/#', 'sport', false),
      ('sport/tennis/#', 'sport', false),
      ('sport/+/player1', 'sport/tennis', false),
    ]) {
      expect(
        MqttSubscriptionTopic(filter).matches(MqttPublicationTopic(topic)),
        expected,
        reason: '$filter $topic',
      );
    }
  });
}
