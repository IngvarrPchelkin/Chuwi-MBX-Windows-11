# CHUWI MiniBook X (N150) — тонкая настройка BIOS и Windows 11

**Модель:** CHUWI MiniBook X N150 · **BIOS:** DNN20A V2.51 · **ОС:** Windows 11 · **Лицензия:** [MIT](LICENSE)

> Чистый вайбкодинг от beZZard-the-human, основная работа проведена Claude AI и прочими AI

<img width="1086" height="253" alt="изображение" src="https://github.com/user-attachments/assets/1b5d021e-9e31-447e-b55b-c9e37f086ed5" />

Программный лимит заряда, управление питанием, кулером и экраном из Windows, разблокировка скрытого BIOS и пошаговые инструкции для **CHUWI MiniBook X N150 / 16 ГБ**.

Проект живой: результаты добавляются по мере тестирования.

> **Важно.** Скрипты обращаются к железу напрямую, а часть шагов меняет настройки прошивки. Ошибка в отдельных пунктах может привести к тому, что ноутбук не включится. Делайте по одному шагу и не трогайте то, что помечено «не трогать». Всё на ваш страх и риск.

## Оглавление

- [Быстрый старт](#быстрый-старт)
- [С чего начать](#с-чего-начать)
- [Что даёт это руководство](#что-даёт-это-руководство)
- [Статус функций](#статус-функций)
- [Документы](#документы)
- [Структура репозитория](#структура-репозитория)
- [Для какой модели](#для-какой-модели)
- [Благодарности и полезные ссылки](#благодарности-и-полезные-ссылки)
- [Участие](#участие)

## Быстрый старт

Только значок с лимитом заряда, без изменений в BIOS:

1. Установите [PawnIO](https://pawnio.eu), скачайте этот репозиторий (**Code → Download ZIP**).
2. Положите `LpcIO.bin` и `IntelMSR.bin` из [PawnIO.Modules](https://github.com/namazso/PawnIO.Modules/releases) в папку `tools`.
3. В PowerShell от администратора, из папки `tools`:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1
   ```

Одной командой, с автозапуском, сторожем и полным удалением: `tools\setup.ps1 -Install` / `-Uninstall`. Подробно: [установка](docs/09-install.md).

Проверки и установка одним скриптом: `tools\minibook.ps1 -Check` (только чтение), `-Full` (проверки, затем установка) или меню без параметров. Каждый скрипт набора работает и отдельно.

## С чего начать

Маршруты идут от безопасного к рискованному. Переходите к следующему, только когда предыдущий работает.

1. **Только Windows, BIOS не трогаем.** `minibook.ps1 -Check`, затем установка ([шаг 9](docs/09-install.md)): лимит заряда, питание, кулер. Свои частоты экрана: [шаг 11](docs/11-refresh-rate.md).
2. **Настройки BIOS.** Подготовка и копия настроек ([00](docs/00-preparation.md)), разблокировка ([01](docs/01-bios-unlock.md)), выгрузка ([02](docs/02-bios-export-scewin.md)), настройки ([03](docs/03-bios-settings.md)), сон ([04](docs/04-sleep-s3.md)), лимиты мощности ([05](docs/05-power-limits-throttlestop.md)), проверка ([06](docs/06-verification.md)). Откат: [08](docs/07-rollback.md).

## Что даёт это руководство

| Что | Было | Стало | Зачем |
|---|---|---|---|
| Сон | Modern Standby (S0) с работающим Wi-Fi | Классический сон S3 + гибернация через 30 мин | Батарея не разряжается за ночь без питания |
| Порог тротлинга | 85 °C | 95 °C | Процессор не сбрасывает частоту раньше времени |
| CFG Lock | Включён | Выключен | Утилиты вроде ThrottleStop могут управлять процессором |
| Загрузка по сети (PXE) | Включена | Выключена | Быстрее старт, меньше лишнего в меню загрузки |
| Лимиты мощности | 12 / 15 Вт (задаёт драйвер Intel) | 15 / 25 Вт через ThrottleStop | В Cinebench надо проверить, но ещё не проверял |

## Статус функций

Статусы: **Работает** (проверено на ноутбуке) · **Частично** · **Не проверено** (сделано, но не опробовано) · **Не получилось** · **В планах**

| Функция | Статус | Где описано |
|---|---|---|
| Лимит заряда из Windows (во сне и при выключении не действует) | Работает | [шаг 8](docs/08-charge-limit.md), [как устроен](docs/10-how-it-works.md#как-устроен-лимит-заряда-коротко-для-пересказа-другу) |
| Разряд до лимита при воткнутом кабеле | Частично | [шаг 8](docs/08-charge-limit.md#разряд-от-сети) |
| Режимы, потолок частоты, турбо-буст, ядра | Работает | [шаг 8](docs/08-charge-limit.md#меню) |
| Лимиты мощности PL1/PL2 | Частично | [шаг 8](docs/08-charge-limit.md#лимиты-мощности), [шаг 5](docs/05-power-limits-throttlestop.md) |
| Управление кулером | Работает: проценты. Не проверено: обороты | [шаг 8](docs/08-charge-limit.md#кулер) |
| Переключение частоты экрана (герцовки) | Работает | [шаг 11](docs/11-refresh-rate.md) |
| Разблокировка BIOS из Windows | Работает | [шаг 1](docs/01-bios-unlock.md) |
| Выгрузка настроек через SCEWIN | Работает | [шаг 2](docs/02-bios-export-scewin.md) |
| CFG Lock, Tcc Offset, Network Stack | Работает | [шаг 3](docs/03-bios-settings.md) |
| Сон S3 и гибернация | Работает: сон. Ночной расход не замерен | [шаг 4](docs/04-sleep-s3.md) |

Полный список с примечаниями: [совместимость](docs/compatibility.md).

## Документы

Пользователю: [установка и удаление](docs/09-install.md) · [значок в трее](docs/08-charge-limit.md) · [как работает каждый скрипт и как откатить](docs/10-how-it-works.md) · [совместимость](docs/compatibility.md).

Настройка BIOS и Windows, по порядку:

0. [Подготовка и безопасность](docs/00-preparation.md): что понадобится и как сделать резервную копию.
1. [Разблокировка скрытого BIOS из Windows](docs/01-bios-unlock.md): через RW-Everything.
2. [Выгрузка всех настроек BIOS в файл](docs/02-bios-export-scewin.md): через SCEWIN, по желанию, но очень полезно.
3. [Какие настройки менять и где они находятся](docs/03-bios-settings.md).
4. [Сон S3 и гибернация](docs/04-sleep-s3.md).
5. [Лимиты мощности через ThrottleStop](docs/05-power-limits-throttlestop.md).
6. [Как проверить, что всё применилось](docs/06-verification.md).
7. [Как всё откатить](docs/07-rollback.md).
8. [Значок в трее: лимит заряда и управление питанием](docs/08-charge-limit.md).
9. [Установка, обновление и удаление значка](docs/09-install.md).
10. [Как работает каждый скрипт](docs/10-how-it-works.md).
11. [Частота обновления экрана](docs/11-refresh-rate.md): CRU, свои частоты, подбор и переключение.
12. [Складывание без отключения клавиатуры](docs/12-tablet-mode.md): идея, не проверено.

Справочное:
- [Железо и прошивки этого ноутбука](docs/hardware.md).
- [Другие проекты и идеи](docs/related-projects.md): что нашли в сети и что ещё можно сделать.
- [Словарь терминов](docs/glossary.md): если встретили непонятное слово.
- [Журнал испытаний](docs/progress-log.md): реальные замеры.
- [Полная выгрузка настроек BIOS DNN20A V2.51](bios/): 4177 параметров, включая скрытые, в том числе таблицей Excel.

## Структура репозитория

```
README.md            эта страница
CONTRIBUTING.md      как дополнять репозиторий
docs/                инструкции и справочники
tools/               скрипты (PowerShell, Python)
config/              карта регистров EC (json) и шаблон профиля ThrottleStop
bios/                выгрузка настроек BIOS
```

| Скрипт | Что делает |
|---|---|
| [`tools/minibook.ps1`](tools/minibook.ps1) | единая точка входа: проверки системы, установка, меню |
| [`tools/setup.ps1`](tools/setup.ps1) | установка и удаление всего набора |
| [`tools/minibook-tray.ps1`](tools/minibook-tray.ps1) | значок в трее: лимит заряда, питание, кулер, экран |
| [`tools/refresh-rate.ps1`](tools/refresh-rate.ps1) | частота экрана: список, установка, переключатель, ярлык, подбор с откатом |
| [`tools/cru-edid-profile.ps1`](tools/cru-edid-profile.ps1) | создаёт EDID с дополнительными частотами для CRU (ничего не меняет в системе) |
| [`tools/throttlestop-setup.ps1`](tools/throttlestop-setup.ps1) | автозапуск ThrottleStop и проверка, что напряжение применилось |
| [`tools/learn-test.ps1`](tools/learn-test.ps1) | проба разряда от сети |
| [`tools/bios-undervolt.ps1`](tools/bios-undervolt.ps1) | настройки андервольта в BIOS (**опасно**) |
| [`tools/tablet-keyboard.ps1`](tools/tablet-keyboard.ps1) | отключение акселерометров, чтобы клавиатура работала в сложенном виде (не проверено) |
| [`tools/check-status.ps1`](tools/check-status.ps1) | отчёт о состоянии, только чтение |
| [`tools/nvram_to_csv.py`](tools/nvram_to_csv.py) | выгрузка BIOS в Excel или CSV |

Справочники в [`config/`](config/): [`ec-registers.json`](config/ec-registers.json) (карта регистров EC со статусами «проверено» и «не проверено») и [`throttlestop-profile.ini`](config/throttlestop-profile.ini) (шаблон, ждёт вашего настоящего `ThrottleStop.ini`).

## Для какой модели

Проверено на конфигурации:
- CHUWI MiniBook X, Intel N150, 16 ГБ LPDDR5, SSD 512 ГБ;
- BIOS **DNN20A V2.51 от 16.04.2025**, EC 0.18;
- Windows 11 24H2 (сборка 26100), Hyper-V включён.

Версия N100 и другие версии BIOS, скорее всего, похожи, но названия и номера настроек (Token) могут отличаться. Если у вас другая версия BIOS, сначала выгрузите свои настройки ([шаг 2](docs/02-bios-export-scewin.md)) и сверьтесь с ними. Подробнее: [совместимость](docs/compatibility.md).

## Благодарности и полезные ссылки

Основа взята из исследования [fstanis/chuwi-minibook](https://github.com/fstanis/chuwi-minibook) для Linux. Оттуда регистр EC для разблокировки BIOS (0xF0 = 0xAA), две ключевые настройки (CFG Lock, Tcc Activation Offset) и вывод о том, что S0ix на этом ноутбуке разряжает батарею. Там же драйверы, патченный thermald, поворот экрана и патч частоты обновления дисплея — всё для Linux.

Другие проекты. Почти всё для Linux; пригодится при переносе набора на Linux и для идей:

- [sonnyp/linux-minibook-x](https://github.com/sonnyp/linux-minibook-x): таблица поддержки железа в Linux. Параметр ядра `video=DSI-1:panel_orientation=right_side_up` для правильного поворота панели, сбой вывода на ядрах 6.6.15–6.9.0, акселерометр MXC6655, физический переключатель планшетного режима (в Windows `PNP0C60` / `INT33D3`), штатные 50 Гц и удачные 60 и 90 Гц на Windows.
- [greymouser/minibook-x-tools](https://github.com/greymouser/minibook-x-tools): планшетный режим для Linux: модуль ядра `cmx`, демоны `cmxd` (угол раскрытия по двум акселерометрам) и `cmxsd` (действия в рабочей среде). В `tools/` скрипт `n150-ec-byte-bios`: запись `0xAA` в регистр EC `0xF0` через `ec_sys` (то же, что шаг 1 здесь, только для Linux).
- [bazmonk/minibook-dual-accelerometer](https://github.com/bazmonk/minibook-dual-accelerometer): форк с правкой для N150. Пояснение, что в Windows угол считает драйвер акселерометров (`mxc6655angle.dll`), и реализация для Linux: драйвер сообщает прошивке о смене режима, а клавиатуру и тачпад отключает сама прошивка.
- [petitstrawberry/minibook-support](https://github.com/petitstrawberry/minibook-support): демоны `tabletmoded`, `keyboardd`, `trackpadd` для MiniBook, MiniBook X и FreeBook N100 (ядро 6.9 и новее), пакет в AUR. Другой подход: виртуальные устройства ввода вместо участия прошивки.
- [knoopx/nix-chuwi-minibook-x](https://github.com/knoopx/nix-chuwi-minibook-x): модули NixOS и Home Manager (планшетный режим, автоповорот). Автор пометил репозиторий устаревшим. Полезны матрицы установки датчика: для N150 `1,0,0;0,1,0;0,0,1`, для N100 `0,-1,0;1,0,0;0,0,1`, и рекомендация использовать `iio-niri` с монитором `DSI-1`.
- [THEDEVIOUS1/CHUWI-MINIBOOK-HACKINTOSH](https://github.com/THEDEVIOUS1/CHUWI-MINIBOOK-HACKINTOSH): EFI для macOS на CHUWI MiniBook. По описанию это старая модель с трекпойнтом, не MiniBook X. Интересны патч автоматического управления кулером из-за перегрева и заметки о разрешении выше 1080p через DVMT. Номера и значения оттуда для MiniBook X не проверены; готовый образ BIOS из репозитория прошивать нельзя.
- [Гист kyryl-bogach](https://gist.github.com/kyryl-bogach/86eac430c4135ae6b200c6467da081a4): не просмотрен (доступ из рабочей среды закрыт), описание будет добавлено.

## Участие

Нашли ошибку, проверили на другой версии BIOS или на N100? Откройте Issue. Что приложить — в [CONTRIBUTING.md](CONTRIBUTING.md). Правки принимаются через Pull Request.

## Лицензия

Документация и скрипты — [MIT](LICENSE). Сторонние программы (RW-Everything, SCEWIN/AMISCE, ThrottleStop, HWiNFO) в репозиторий не входят, ссылки на официальные источники — в документах.
