// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Russian (`ru`).
class AppLocalizationsRu extends AppLocalizations {
  AppLocalizationsRu([String locale = 'ru']) : super(locale);

  @override
  String get renewTrust => 'Не удалось подтвердить сопряжение. Если вы узнаёте этот компьютер, удалите сопряжение и подключитесь заново.';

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
  String forgetDevice(String name) {
    return 'Удалить сопряжение с «$name»';
  }

  @override
  String forgetDeviceTitle(String name) {
    return 'Удалить сопряжение с «$name»?';
  }

  @override
  String get forgetDeviceMessage =>
      'На этом компьютере удалятся ключ сопряжения и сохранённый адрес для пробуждения. Если это устройство подключено, его сеанс завершится. Для следующего подключения потребуется повторное сопряжение.';

  @override
  String get forget => 'Удалить';

  @override
  String get forgetFailed => 'Не удалось удалить сопряжение. Проверьте доступ к защищённому хранилищу и повторите попытку.';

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
  String get backgroundHint => 'Пока включён приём, Mac не засыпает при бездействии. При закрытии окна можно оставить приём в фоне.';

  @override
  String get backgroundActive => 'TCP-DIRECT передаёт видео без шифрования, включая экран блокировки.';

  @override
  String get hostCloseTitle => 'Оставить приём подключений в фоне?';

  @override
  String get hostCloseMessage =>
      'Сопряжённые устройства смогут подключаться к этому Mac. Чтобы вернуться в приложение, нажмите его значок в Dock. При выходе все подключения прервутся.';

  @override
  String get keepHosting => 'Оставить в фоне';

  @override
  String get quitApplication => 'Выйти';

  @override
  String get backgroundDisplay =>
      'macOS не удалось подготовить виртуальный дисплей. Проверьте разрешения на Mac или снизьте разрешение экрана либо частоту обновления.';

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
  String get unknownPlatform => 'Платформа неизвестна';

  @override
  String get approvalAccess =>
      'Разрешить просмотр экрана и управление этим ПК? Устройство сможет подключаться повторно без подтверждения, пока включён приём.';

  @override
  String get approvalHint => 'Имя и платформу сообщает устройство. Проверьте IP-адрес и разрешайте только ожидаемые подключения.';

  @override
  String get deny => 'Отклонить';

  @override
  String get allow => 'Разрешить';

  @override
  String get automatic => 'Авто';

  @override
  String get connectToComputer => 'Подключение к ПК';

  @override
  String get pairComputer => 'Сопряжение с ПК';

  @override
  String get cancel => 'Отмена';

  @override
  String get connecting => 'Подключение…';

  @override
  String get connect => 'Подключиться';

  @override
  String get requestAccess => 'Запросить доступ';

  @override
  String get enterOnOther => 'Введите этот код на другом ПК.';

  @override
  String get waitingApproval => 'Ожидаем подтверждения на другом ПК…';

  @override
  String get pasteCode => 'Вставьте одноразовый код с компьютера, на котором включён приём.';

  @override
  String get connectionCode => 'Код подключения';

  @override
  String get address => 'IPv4-адрес (необязательно)';

  @override
  String get addressHint => 'Адрес из кода используется, если поле пустое.';

  @override
  String get pairOnOther => 'На другом ПК появится запрос на подключение.';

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
    return 'Авто · $value FPS';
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
  String get hideLocalCursor => 'Скрывать локальный курсор';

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
  String get displayUnsupported => 'Хост не поддерживает запрошенный режим дисплея. Обновите приложение на хосте.';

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
  String get highFrameRate => 'Для частоты выше 60 FPS нужен нативный HEVC';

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
