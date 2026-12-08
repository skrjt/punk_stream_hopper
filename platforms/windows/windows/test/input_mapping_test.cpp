#include "input_mapping.h"

#include <iostream>
#include <limits>

namespace {

bool Check(bool condition, const char* message) {
  if (!condition) {
    std::cerr << message << '\n';
  }
  return condition;
}

}  // namespace

int main() {
  using punk_windows::MouseButtonIndex;
  using punk_windows::PixelCoordinate;
  using punk_windows::ScanCodeForHidUsage;
  using punk_windows::WheelDelta;

  bool passed = true;
  passed &= Check(PixelCoordinate(0, -1920, 1920) == -1920,
                  "Левая граница монитора с отрицательным смещением");
  passed &= Check(PixelCoordinate(1, -1920, 1920) == -1,
                  "Последний пиксель до границы соседнего монитора");
  passed &= Check(PixelCoordinate(0.5, 1440, 1080) == 1980,
                  "Середина монитора со смещением");
  passed &= Check(PixelCoordinate(-0.2, 0, 10) == 0 &&
                      PixelCoordinate(1.2, 0, 10) == 9,
                  "Координата ограничивается пикселями монитора");
  passed &= Check(!PixelCoordinate(0, 0, 0) &&
                      !PixelCoordinate(std::numeric_limits<double>::quiet_NaN(), 0, 10),
                  "Некорректная геометрия и координаты отклоняются");
  passed &= Check(ScanCodeForHidUsage(0x00070004) == 0x001e &&
                      ScanCodeForHidUsage(0x0007001d) == 0x002c,
                  "Буквы A и Z соответствуют физическим позициям");
  passed &= Check(ScanCodeForHidUsage(0x0007004f) == 0xe04d &&
                      ScanCodeForHidUsage(0x00070058) == 0xe01c &&
                      ScanCodeForHidUsage(0x00070048) == 0xe11d45,
                  "Стрелка, NumPad Enter и Pause сохраняют расширенные коды");
  passed &= Check(ScanCodeForHidUsage(0x000700e0) == 0x001d &&
                      ScanCodeForHidUsage(0x000700e4) == 0xe01d &&
                      ScanCodeForHidUsage(0x000700e6) == 0xe038,
                  "Левый и правый модификаторы различаются");
  passed &= Check(!ScanCodeForHidUsage(0x000700ff) &&
                      !ScanCodeForHidUsage(0x000c0004) &&
                      !ScanCodeForHidUsage(0x100070004),
                  "Неизвестные клавиши и страницы не преобразуются во ввод");
  passed &= Check(MouseButtonIndex(1) == 0 && MouseButtonIndex(2) == 1 &&
                      MouseButtonIndex(4) == 2 && MouseButtonIndex(8) == 3 &&
                      MouseButtonIndex(16) == 4 && !MouseButtonIndex(3) &&
                      !MouseButtonIndex(0),
                  "Индексы поддерживают отдельные кнопки Flutter");
  passed &= Check(WheelDelta(100) == 120 && WheelDelta(-100) == -120 &&
                      WheelDelta(25) == 30 && WheelDelta(0) == 0,
                  "Прокрутка сохраняет направление и мелкие шаги");
  passed &= Check(WheelDelta(1e80) == 1200 &&
                      !WheelDelta(std::numeric_limits<double>::infinity()),
                  "Большая прокрутка ограничивается, бесконечность отклоняется");
  return passed ? 0 : 1;
}
