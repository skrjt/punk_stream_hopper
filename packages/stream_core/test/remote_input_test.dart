import 'package:stream_core/stream_core.dart';
import 'package:test/test.dart';

void main() {
  group('$RemoteInput', () {
    test('Восстанавливает нажатие мыши с координатами рабочего стола', () {
      const event = PointerButton(button: 2, pressed: true, x: 0.3, y: 1);

      expect(RemoteInput.decode(event.encode())?.encode(), event.encode());
    });

    test('Восстанавливает отпускание физической клавиши', () {
      const event = KeyboardInput(0x000700e1, pressed: false);

      expect(RemoteInput.decode(event.encode())?.encode(), event.encode());
    });

    test('Восстанавливает движение, прокрутку и сброс ввода', () {
      const events = [MovePointer(0, 1), ScrollInput(-120, 45), ReleaseInput()];

      for (final event in events) {
        expect(RemoteInput.decode(event.encode())?.encode(), event.encode());
      }
    });

    test('Отбрасывает неверный формат и координаты за границами экрана', () {
      const events = [
        '[0,-0.1,0.5]',
        '[0,NaN,0.5]',
        '[1,3,true,0.2,0.4]',
        '[3,-1,false]',
        '[4,false]',
        'not JSON',
      ];

      for (final event in events) {
        expect(RemoteInput.decode(event), isNull);
      }
    });
  });
}
