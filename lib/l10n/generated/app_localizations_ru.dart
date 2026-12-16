// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get renewTrust => 'Доверие к этому ПК нужно подтвердить заново.';

  @override
  String get connectFailed => 'Не удалось подключиться';

  @override
  String get hostingFailed => 'Не удалось включить приём';

  @override
  String get close => 'Закрыть';

  @override
  String get devices => 'Устройства';

  @override
  String get devicesHint => 'Управляйте компьютерами в одной локальной сети.';

  @override
  String get addDevice => 'Добавить ПК';

  @override
  String get networkDevices => 'Сопряжённые и найденные устройства';

  @override
  String get deviceOnline => 'В сети';

  @override
  String get deviceOffline => 'Не в сети';

  @override
  String get deviceWaking => 'Пробуждаем…';

  @override
  String get wakeTimeout => 'Компьютер не появился в сети за 20 секунд. Проверьте пробуждение по сети, MAC-адрес и приём в PSH.';

  @override
  String get wakeAddress => 'MAC-адрес';

  @override
  String get wakeHelp =>
      'Один раз укажите MAC-адрес сетевого адаптера. На Mac включите пробуждение для доступа по сети и оставьте приём в PSH включённым. Оба устройства должны быть в одной локальной сети.';

  @override
  String get wakeInvalid => 'Укажите корректный адрес сетевого адаптера.';

  @override
  String get wakeFailed => 'Не удалось отправить запрос на пробуждение. Проверьте подключение к локальной сети.';

  @override
  String get selectDevice => 'Выберите компьютер для подключения. Если он не в сети, PSH попробует его разбудить.';

  @override
  String get noDevices => 'Устройств пока нет';

  @override
  String get enableHostingHint => 'Включите приём на другом компьютере.';

  @override
  String deviceOptions(String name) {
    return 'Параметры подключения к $name';
  }

  @override
  String get allowConnections => 'Разрешить подключения к этому ПК';

  @override
  String get confirmRequests => 'Подтверждайте запросы от устройств в локальной сети.';

  @override
  String get enableRequests => 'Включите приём, чтобы другие устройства могли запросить доступ.';

  @override
  String get backgroundHosting => 'Фоновый доступ к Mac';

  @override
  String get backgroundHint => 'Не давать Mac засыпать и будить основной экран при подключении. Экран по-прежнему может блокироваться.';

  @override
  String get backgroundActive => 'Закрытие окна не остановит приём. TCP-DIRECT передаёт видео без шифрования, включая экран блокировки.';

  @override
  String get backgroundBusy => 'Сначала завершите входящее подключение, затем измените фоновый доступ.';

  @override
  String get backgroundDisplay =>
      'macOS не предоставила доступ к основному экрану. Проверьте разрешения на запись экрана и удалённый рабочий стол на Mac.';

  @override
  String get stopHosting => 'Остановить приём';

  @override
  String get startHosting => 'Включить приём';

  @override
  String get showInvitation => 'Показать приглашение';

  @override
  String get invitationTitle => 'Приглашение для подключения';

  @override
  String get invitationExpired => 'Приглашение больше недоступно.';

  @override
  String get done => 'Готово';

  @override
  String get copyInvitation => 'Скопировать приглашение';

  @override
  String get shareInvitation => 'Передайте этот одноразовый код устройству, которому хотите дать доступ к экрану и управлению.';

  @override
  String get copied => 'Приглашение скопировано';

  @override
  String get copyManually => 'Код можно выделить и скопировать вручную';

  @override
  String get connectionRequest => 'Запрос на подключение';

  @override
  String requestAccessFrom(String name) {
    return '$name запрашивает доступ к этому ПК.';
  }

  @override
  String get enterCode => 'Введите код, показанный на другом ПК.';

  @override
  String get pairingCode => 'Код сопряжения';

  @override
  String get codeMismatch => 'Код не совпадает';

  @override
  String get deny => 'Отклонить';

  @override
  String get allow => 'Разрешить';

  @override
  String get automatic => 'Авто';

  @override
  String get primaryDisplay => 'Основной дисплей';

  @override
  String get virtualPrimary => 'Основной виртуальный без зеркала';

  @override
  String get virtualExtended => 'Отдельный виртуальный дисплей';

  @override
  String get currentPrimary => 'Текущий основной экран';

  @override
  String get connectToComputer => 'Подключение к ПК';

  @override
  String get pairComputer => 'Сопряжение с ПК';

  @override
  String get cancel => 'Отмена';

  @override
  String get confirm => 'Подтвердить';

  @override
  String get connecting => 'Подключение…';

  @override
  String get connect => 'Подключиться';

  @override
  String get requestAccess => 'Запросить доступ';

  @override
  String get enterOnOther => 'Введите этот код на другом ПК.';

  @override
  String get waitingApproval => 'Ожидание подтверждения на другом ПК.';

  @override
  String get confirmPairing => 'Подтвердите сопряжение на этом ПК.';

  @override
  String get pasteCode => 'Вставьте одноразовый код с компьютера, на котором включён приём.';

  @override
  String get connectionCode => 'Код подключения';

  @override
  String get address => 'IPv4-адрес (необязательно)';

  @override
  String get addressHint => 'Адрес из кода используется, если поле пустое.';

  @override
  String get pairOnOther => 'На другом ПК нужно ввести код сопряжения.';

  @override
  String get hostDisplay => 'Дисплей хоста';

  @override
  String get hostDisplayHint => 'Режим экрана задаётся в настройках хоста.';

  @override
  String get macDisplayHint =>
      'На время сеанса виртуальный экран становится основным на Mac. Подключённые мониторы остаются отдельными экранами.';

  @override
  String get windowsDisplayHint => 'Хосты Windows и Linux передают основной экран. Отдельный виртуальный дисплей доступен на macOS.';

  @override
  String get lanOnly => 'Только локальный маршрут';

  @override
  String get lanOnlyHint => 'Исключает VPN-адреса при выборе маршрута WebRTC.';

  @override
  String get keyboardHint =>
      'Щёлкните по изображению, чтобы управлять компьютером, или за его пределами, чтобы вернуть фокус. Выход из полного экрана — Shift+Esc или кнопка на верхней панели.';

  @override
  String get remoteDesktop => 'Удалённый рабочий стол';

  @override
  String get streamSettings => 'Настройки стрима';

  @override
  String get exitFullscreen => 'Выйти из полноэкранного режима';

  @override
  String get fullscreen => 'На весь экран';

  @override
  String get disconnect => 'Завершить сеанс';

  @override
  String bitrate(String value) {
    return '$value Мбит/с';
  }

  @override
  String desktopSize(int width, int height) {
    return 'Рабочий стол $width × $height';
  }

  @override
  String requestedSize(int width, int height) {
    return 'Запрошен стол $width × $height';
  }

  @override
  String targetSize(int width, int height) {
    return 'Цель видео $width × $height';
  }

  @override
  String get controlLatency => 'Задержка управления';

  @override
  String get networkLatency => 'Задержка сети';

  @override
  String roundTrip(String label, String value) {
    return '$label (RTT) $value мс';
  }

  @override
  String jitter(String value) {
    return 'Джиттер $value мс';
  }

  @override
  String loss(String value) {
    return 'Потери $value%';
  }

  @override
  String get backgroundMode => 'Фоновый режим · до 15 FPS';

  @override
  String autoLimit(int value) {
    return 'Авто · до $value FPS';
  }

  @override
  String buffer(String value) {
    return 'Буфер $value мс';
  }

  @override
  String droppedCount(int value) {
    return 'Пропущено кадров: $value';
  }

  @override
  String decode(String value) {
    return 'Декодирование $value мс/кадр';
  }

  @override
  String keyFrameCount(int value) {
    return 'Ключевых кадров: $value';
  }

  @override
  String freezeCount(int value) {
    return 'Пауз: $value';
  }

  @override
  String capture(String value) {
    return 'Захват $value FPS';
  }

  @override
  String encode(String value) {
    return 'Кодирование $value FPS';
  }

  @override
  String encodeTime(String value) {
    return '$value мс/кадр';
  }

  @override
  String capacity(String value) {
    return 'Оценка канала $value Мбит/с';
  }

  @override
  String get bandwidthLimited => 'Поток ограничен сетью';

  @override
  String get cpuLimited => 'Поток ограничен нагрузкой хоста';

  @override
  String get streamStatistics => 'Статистика стрима';

  @override
  String get stalled => 'Задержка кадров';

  @override
  String get frozen => 'Пауза воспроизведения';

  @override
  String get severeLoss => 'Высокие потери пакетов';

  @override
  String get unstablePlayback => 'Высокий джиттер и пропуски кадров';

  @override
  String get buffering => 'Долгая буферизация';

  @override
  String get packetLoss => 'Потери пакетов';

  @override
  String get elevatedJitter => 'Повышенный джиттер';

  @override
  String get droppedFrames => 'Пропуски кадров';

  @override
  String get excellent => 'Отличное';

  @override
  String get fair => 'Среднее';

  @override
  String get poor => 'Плохое';

  @override
  String get insufficient => 'Недостаточно данных';

  @override
  String get streamQuality => 'Качество стрима · ';

  @override
  String get showToolbar => 'Показать панель сеанса';

  @override
  String get waitingVideo => 'Ожидание изображения…';

  @override
  String get customResolution => 'Своё разрешение';

  @override
  String get matchRefresh => 'По частоте монитора';

  @override
  String get desktopResolution => 'Разрешение рабочего стола';

  @override
  String get matchMonitor => 'Как на этом мониторе';

  @override
  String get invalidDesktop => 'Введите чётные размеры от 320 × 240. Максимум 7680 по каждой стороне и не более 8 294 400 пикселей.';

  @override
  String get resolution => 'Разрешение';

  @override
  String get matchDesktop => 'Как рабочий стол';

  @override
  String get invalidVideo => 'Введите положительные чётные размеры. Максимум 7680 по каждой стороне и не более 8 294 400 пикселей.';

  @override
  String get frameRate => 'Частота кадров';

  @override
  String get pixelWidth => 'Ширина, пикс.';

  @override
  String get pixelHeight => 'Высота, пикс.';

  @override
  String get syncClipboard => 'Синхронизировать буфер обмена';

  @override
  String get reduceQuality => 'Снижать качество вне фокуса';

  @override
  String get statisticsFull => 'Полная';

  @override
  String get statisticsCompact => 'Краткая';

  @override
  String get statisticsHidden => 'Скрыта';

  @override
  String compactRtt(String value) {
    return 'RTT $value мс';
  }

  @override
  String get temporaryTrustShort => 'Доверие действует до закрытия PSH';

  @override
  String get applying => 'Применение…';

  @override
  String get apply => 'Применить';

  @override
  String get settingsTimeout => 'Хост не ответил на запрос изменения качества.';

  @override
  String get settingsFailure => 'Не удалось изменить качество стрима.';

  @override
  String get language => 'Язык';

  @override
  String get systemLanguage => 'Как в системе';

  @override
  String get unsupported => 'PSH поддерживает Windows, macOS и Linux.';

  @override
  String get commandFailed => 'Не удалось выполнить команду.';

  @override
  String delivery(String value) {
    return 'Доставка кадра ≈ $value мс';
  }

  @override
  String processing(String value) {
    return 'Обработка на клиенте $value мс';
  }

  @override
  String get temporaryTrust => 'Защищённое хранилище недоступно. Доверие сохранится до выхода.';

  @override
  String sourceLimit(int width, int height) {
    return 'Текущий источник ограничивает поток до $width × $height';
  }

  @override
  String get viewerOnly => 'На этой платформе доступен просмотр удалённого рабочего стола';

  @override
  String get startFailed => 'Не удалось запустить трансляцию';

  @override
  String get stopFailed => 'Не удалось корректно завершить трансляцию';

  @override
  String get sessionFailed => 'Не удалось корректно завершить сеанс';

  @override
  String get fullscreenFailed => 'Не удалось изменить полноэкранный режим';

  @override
  String get sessionEnded => 'Удалённый сеанс завершён';

  @override
  String get discoveryFailed => 'Обнаружение устройств недоступно. Нажмите «Добавить ПК», чтобы подключиться по приглашению.';

  @override
  String get updateHost => 'Обновите PSH на удалённом ПК для сопряжения с подтверждением';

  @override
  String timeout(String action) {
    return '$action. Устройство не ответило вовремя.';
  }

  @override
  String checkNetwork(String action) {
    return '$action. Проверьте сеть и запуск трансляции.';
  }

  @override
  String get invitationMismatch => 'Приглашение не подходит для этого устройства';

  @override
  String get invitationUsed => 'Приглашение уже использовано. Запустите трансляцию заново';

  @override
  String get displayUnsupported => 'Хост не поддерживает выбранный режим дисплея.';

  @override
  String negotiationFailed(int status) {
    return 'Не удалось согласовать подключение ($status)';
  }

  @override
  String get hostBusy => 'У хоста уже есть активный запрос или сеанс';

  @override
  String get denied => 'Запрос подключения отклонён';

  @override
  String get approvalExpired => 'Время подтверждения подключения истекло';

  @override
  String get notHosting => 'Хост сейчас не принимает подключения';

  @override
  String requestFailed(int status) {
    return 'Не удалось отправить запрос подключения ($status)';
  }

  @override
  String get screenPermission =>
      'Разрешите запись экрана для PSH в разделе «Запись экрана и системного аудио». Затем перезапустите приложение и снова включите приём.';

  @override
  String get inputPermission => 'Разрешите управление для PSH в разделе «Универсальный доступ» и снова включите приём.';

  @override
  String get macVersion => 'Для захвата экрана требуется macOS 13 или новее.';

  @override
  String get macDisplay => 'Не удалось подготовить дисплей Mac. Проверьте настройки экрана хоста.';

  @override
  String get invalidInvitation => 'Проверьте полное приглашение PSH и локальный IPv4-адрес.';

  @override
  String get invalidRoute => 'Проверьте LAN-адрес хоста и разрешите доступ к локальной сети в настройках VPN.';

  @override
  String get unsupportedMode => 'Этот режим подключения недоступен на этой платформе.';

  @override
  String get qualityRejected => 'Хост не применил параметры видео. Задайте их при новом подключении.';

  @override
  String get highFrameRate => 'Для 90 или 120 FPS нужен нативный HEVC';

  @override
  String get nativeResolution => 'Разрешение нативного HEVC задаётся при подключении.';

  @override
  String get languageName => 'Русский';

  @override
  String get linuxX11 => 'Для приёма подключений нужен рабочий стол X11 с XTest. Войдите в сеанс X11, чтобы поделиться экраном.';

  @override
  String get linuxDisplay => 'Для трансляции в Linux нужен один экран X11. Отключите другие мониторы и повторите попытку.';

  @override
  String get linuxAudioServer =>
      'Не удалось подключиться к звуковому серверу. Запустите PulseAudio или PipeWire Pulse и повторите попытку.';

  @override
  String get slowFrames => 'Кадры приходят с задержкой';
}
