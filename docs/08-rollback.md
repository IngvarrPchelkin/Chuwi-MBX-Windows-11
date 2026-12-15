# 8. Как всё откатить

## Одна настройка

Зайдите в BIOS (с разблокировкой, [шаг 1](01-bios-unlock.md)) и верните пункту заводское значение. Заводские значения есть в [таблице настроек](03-bios-settings.md) и в выгрузке [`bios/`](../bios/) (строка `BIOS Default`).

## Все настройки BIOS сразу

В BIOS нажмите **F9** (Load Optimized Defaults) → Yes → **F10** → Yes. Все параметры вернутся к заводским, включая скрытые.

Через SCEWIN возвращайте **только отдельные пункты**: для андервольта `bios-undervolt.ps1 -Revert`. Полный дамп (`nvram_STOCK.txt`) целиком не импортируйте: в нём номера и смещения привязаны к конкретной версии BIOS, и неудачный импорт чуть не превратил один из ноутбуков в «кирпич». Настоящая страховка от этого: [копия микросхемы](14-flash-backup.md).

## Настройки Windows

PowerShell от администратора.

Гибернация после сна — выключить переход:
```powershell
powercfg /change hibernate-timeout-dc 0
powercfg /change hibernate-timeout-ac 0
```

Сеть во время Modern Standby — вернуть:
```powershell
powercfg /setdcvalueindex scheme_current sub_none F15576E8-98B7-4186-B944-EAFA664402D9 1
powercfg /setacvalueindex scheme_current sub_none F15576E8-98B7-4186-B944-EAFA664402D9 1
powercfg /setactive scheme_current
```

ThrottleStop — убрать автозапуск и перезагрузиться: лимиты вернутся к значениям драйвера Intel.
```powershell
.\throttlestop-setup.ps1 -Uninstall -Path C:\ThrottleStop     # если ставили нашим скриптом
schtasks /delete /tn "ThrottleStop" /f                         # если создавали задачу вручную
```

## Значок лимита заряда и режимы

Проще всего одной командой (возвращает и настройки Windows из снимка), PowerShell от администратора, из папки `tools`:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook.ps1 -Uninstall
```
Или только значок и автозапуск:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\minibook-tray.ps1 -Uninstall
```
Перед этим выйдите из значка через меню. Полный порядок удаления: [шаг 11](11-install.md#удаление).

EC после этого работает как обычно. Режимы меняют активную схему электропитания: перед удалением выберите режим «Сбалансированный». Он снимает потолок частоты.

## Вернуть защиту Windows

Когда закончите эксперименты:
1. Безопасность Windows → Безопасность устройства → Сведения об изоляции ядра.
2. Включите **Список заблокированных уязвимых драйверов**.
3. Включите **Целостность памяти**.
4. Перезагрузитесь.

Настройки BIOS при этом сохраняются. Перестанут запускаться RW-Everything и SCEWIN, и, возможно, ThrottleStop. Если они снова понадобятся, временно выключите защиту.
