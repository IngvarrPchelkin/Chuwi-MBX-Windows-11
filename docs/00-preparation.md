# 0. Подготовка и безопасность

## Что понадобится

| Программа | Зачем | Где взять |
|---|---|---|
| RW-Everything | Разблокировка BIOS и проверка регистров процессора | [rweverything.com](http://rweverything.com/download/) |
| SCEWIN (AMISCE) | Выгрузка всех настроек BIOS в текстовый файл (по желанию) | См. [шаг 2](02-bios-export-scewin.md) |
| HWiNFO | Датчики: мощность, температура, частоты | [hwinfo.com](https://www.hwinfo.com/download/) |
| ThrottleStop | Лимиты мощности процессора | [TechPowerUp](https://www.techpowerup.com/download/techpowerup-throttlestop/) |
| Cinebench R23 | Нагрузочный тест, чтобы сравнить до и после | [Maxon](https://www.maxon.net/en/downloads/cinebench-r23-downloads) |
| Custom Resolution Utility (CRU) | ПО для задания сторонних профилей панели | [CRU Resolution](https://cruresolution.com/#download) |

Ещё нужно:
- зарядить ноутбук хотя бы до 50% и держать на зарядке во время работы в BIOS;
- права администратора в Windows;
- около часа свободного времени на первый проход.

Аварийный откат: в BIOS клавиша **F9** (Load Optimized Defaults) возвращает заводские значения, но только пока BIOS открывается. Подробнее в [шаге 7](07-rollback.md).

## Исходный замер

Откройте **PowerShell от имени администратора** (Пуск → правый клик → «Терминал (администратор)») и выполните:

```powershell
# 1. Какие режимы сна доступны
powercfg /a

# 2. Скорость памяти (запишите число МБ/с)
winsat mem

# 3. Время загрузки BIOS в секундах
(Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power").FwPOSTTime / 1000
```

То же время видно в Диспетчере задач → «Автозагрузка приложений» → вверху «Время последнего BIOS».

> Если вы заходили в BIOS при последнем включении, время будет огромным (например, 1239 с): Windows считает всё время, проведённое в меню. Для честного замера перезагрузитесь ещё раз, не заходя в BIOS.

Есть скрипт, который собирает всё это сразу: [`tools/check-status.ps1`](../tools/check-status.ps1).

Для теста производительности: Cinebench R23 → File → Advanced benchmark → Minimum test duration 10 минут → Multi Core. Параллельно HWiNFO в режиме «Только датчики». Запишите балл, мощность пакета (CPU Package Power), максимальную температуру и частоту.

Дальше: [1. Разблокировка BIOS](01-bios-unlock.md).
