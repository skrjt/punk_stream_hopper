import 'dart:async';

import 'package:stream_lan/src/lan_message.dart';
import 'package:test/test.dart';

void main() {
  group('$LanMessage', () {
    const tooLarge = FormatException('Exceeded the size limit');
    const message = LanMessage(maxBytes: 4, timeout: Duration(seconds: 1), timeoutMessage: 'deadline', tooLarge: tooLarge);

    test('decodes a split UTF-8 character at the exact byte limit', () async {
      final chunks = Stream.fromIterable([
        [34, 195],
        [169, 34],
      ]);

      expect(await message.readJson(chunks), 'é');
    });

    test('cancels the source as soon as the combined size exceeds the limit', () async {
      final source = StreamController<List<int>>();
      addTearDown(source.close);
      final reading = message.readJson(source.stream);
      source.add([1, 2, 3]);
      source.add([4, 5]);

      await expectLater(reading, throwsA(same(tooLarge)));
      expect(source.hasListener, isFalse);
    });

    test('rejects an expired deadline without waiting for input', () async {
      const expired = LanMessage(maxBytes: 4, timeout: Duration.zero, timeoutMessage: 'deadline', tooLarge: tooLarge);
      await expectLater(expired.readJson(const Stream.empty()), throwsA(isA<TimeoutException>()));
    });
  });
}
