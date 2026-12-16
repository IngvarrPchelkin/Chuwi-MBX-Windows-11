# 3. Какие настройки BIOS менять и где они находятся

Перед этим шагом BIOS должен быть разблокирован ([шаг 1](01-bios-unlock.md)).

Названия разделов могут немного отличаться. Если не нашли пункт, найдите его по названию в выгрузке ([шаг 2](02-bios-export-scewin.md)).

## Рекомендуемые изменения

Делайте по одному, с проверкой после каждого ([шаг 6](06-verification.md)).

### 1. CFG Lock → Disabled

**Где:** Advanced → Power & Performance → CPU - Power Management Control → CPU Lock Configuration → **CFG Lock**
**Token:** `286`. **Было:** Enabled. **Ставим:** Disabled.

**Зачем.** Этот флаг запрещает Windows-программам менять управление энергосбережением процессора (регистр MSR 0xE2). Пока он включён, ThrottleStop и подобные утилиты работают не полностью.
**Риск:** минимальный.

### 2. Tcc Activation Offset → 10

**Где:** Advanced → Thermal Configuration → CPU Thermal Configuration → **Tcc Activation Offset**
**Token:** `2AA`. **Было:** 20. **Ставим:** 10.

**Зачем.** Максимальная температура N150 (TjMax) — 105 °C. Процессор начинает сбрасывать частоту при «TjMax минус смещение». Заводское смещение 20 даёт порог 85 °C, это очень рано. Со смещением 10 порог — 95 °C, у процессора остаётся больше запаса под нагрузкой. Это значение рекомендует и [fstanis](https://github.com/fstanis/chuwi-minibook/blob/main/docs/thermald.md).
**Риск:** небольшой. Корпус под нагрузкой будет горячее. Аварийная защита (Critical 119 °C, PROCHOT) остаётся.

Пункт **Tcc Offset Lock Enable** оставьте **Enabled**: он защищает это значение от изменения из Windows.

### 3. Low Power S0 Idle Capability → Disabled (переход на сон S3)

**Где:** Advanced → RC ACPI Settings → **Low Power S0 Idle Capability**
**Token:** `2718`. **Было:** Enabled. **Ставим:** Disabled.

**Зачем.** Сейчас ноутбук спит в режиме Modern Standby (S0): внутри «сна» работают Wi-Fi и фоновые задачи, и батарея заметно садится за ночь. При выключении этого пункта Windows переходит на классический сон S3 (Suspend to RAM): всё, кроме памяти, обесточено. Подробности и проверка — в [шаге 4](04-sleep-s3.md).
**Риск:** средний. После пробуждения может не работать отдельное устройство (тачскрин, датчики). Это проверяется и откатывается за минуту.

### 4. Network Stack → Disabled

**Где:** Advanced → Network Stack Configuration → **Network Stack**
**Token:** `4F5`. **Было:** Enabled. **Ставим:** Disabled.

**Зачем.** Это загрузка по сети (PXE). У MiniBook X нет проводной сети, функция бесполезна, но BIOS тратит на неё время при старте. На Wi-Fi в Windows не влияет.
**Риск:** нет.

### 5. Memory Test on Warm Boot → Disabled (по желанию)

**Где:** Chipset → System Agent (SA) Configuration → Memory Configuration → **Memory Test on Warm Boot**. Пункт может быть скрыт и в меню не показываться.
**Token:** `541`. **Было:** Enabled. **Ставим:** Disabled.

**Зачем.** Немного ускоряет перезагрузку: BIOS пропускает быструю проверку памяти.
**Риск:** минимальный. Если пункта нет в меню, пропустите.

## Нашли, но менять не нужно

| Настройка | Значение | Почему не трогаем |
|---|---|---|
| Power Limit 1 Override / Power Limit 1 (`213`/`214`) | Disabled / 0 | Подсказка BIOS: для обычных процессоров значение не может быть выше базовой мощности (TDP 6 Вт). Поднять PL1 так не получится. В Windows лимиты всё равно переписывает драйвер Intel ([шаг 5](05-power-limits-throttlestop.md)) |
| Package Power Limit MSR Lock (`212`) | Disabled | Уже разблокировано, менять лимиты из Windows можно |
| Charging Method (`2F3`) | Normal Charging | Есть Fast Charging, но быстрая зарядка сильнее греет батарею и область зарядки (она и так около 55 °C) |
| Integrated Thunderbolt Support (`2881`) | Enabled | Порты Thunderbolt и TCSS xHCI уже выключены, выигрыша не будет, а USB-C можно сломать |
| DVMT Pre-Allocated (`2782`) | 60 МБ | Windows выделяет видеопамять динамически, это значение почти ни на что не влияет |
| Aperture Size (`2781`) | 256 МБ | Нормально для встроенной графики |
| Native ASPM, L1 Substates | Auto, L1.1 и L1.2 | Энергосбережение PCIe уже настроено правильно |
| Package C State Limit (`1BD`) | Auto (фактически C10) | Уже самый глубокий режим простоя |
| SA GV (`2765`) | Fixed to 1st Point (4000 MT/s) | Можно поднять, но это эксперимент, см. [шаг 7](07-memory-experiment.md) |

## Что не трогать, хотя и выглядит интересно

Эти разделы и пункты могут сделать ноутбук незапускаемым или нестабильным:
- **Firmware Configuration** (`2F7`) = Test. Значение необычное, но оно заводское. Не меняйте.
- **Всё в VR Settings** (IccMax, Loadline, TDC) — питание процессора.
- **BCLK**, **CPU Flex Ratio Override**, **Voltage Offset / Override** в BIOS. Про андервольт из Windows см. [ниже](#андервольт).
- **Memory Configuration**, кроме описанного в [шаге 7](07-memory-experiment.md): тайминги, каналы, ODT.
- **Debug Settings**, **Intel Trusted Execution (TXT)**, **ME** (Management Engine).
- **Secure Boot** и ключи, если не знаете точно, зачем.
- Строки в выгрузке с пометкой `// Do NOT change this line`: это служебные поля, не значения.

Дальше: [4. Сон S3 и гибернация](04-sleep-s3.md).

## Андервольт

Заводские настройки, которые его закрывают (из [выгрузки](../bios/DNN20A_V2.51_settings.csv)):

| Настройка | Сейчас | Нужно |
|---|---|---|
| `UnderVolt Protection` | Enabled | Disabled |
| `Overclocking Lock` | Enabled | Disabled |
| `OverClocking Feature` | Disabled | Enabled |

Этих пунктов (кроме `Overclocking Lock`) в меню BIOS не видно. Их меняет [`tools/bios-undervolt.ps1`](../tools/bios-undervolt.ps1):
положите его в папку с SCEWIN и запустите без параметров (проверка), затем с `-Apply`. Он берёт свежую выгрузку, записывает
только эти три блока и сверяет, что остальное не изменилось. **Не импортируйте полный или старый дамп.**

Мы эти флаги проверили (ниже), но из Windows смещение процессор всё равно не принимает: пункт «Андервольт» из значка убран. Остаётся смещение в самом BIOS (`-Offset`), оно переживает перезагрузку, и неудачное значение без программатора может оставить ноутбук незагружаемым. Поэтому делайте его только после [копии микросхемы](14-flash-backup.md). Отключение `UnderVolt Protection` также снимает защиту от атак через напряжение (Plundervolt).

### Небольшой лог

14.12.2026: все три настройки записались, но процессор по-прежнему сообщает 0 мВ. Возможная причина — защита на основе
виртуализации: при работающем гипервизоре Windows не даёт менять напряжение. Проверка (от администратора):

```powershell
(Get-CimInstance Win32_ComputerSystem).HypervisorPresent   # True = гипервизор работает
```

Чтобы проверить без него: выключите «Безопасность Windows → Безопасность устройства → Изоляция ядра → Целостность памяти»,
выполните `bcdedit /set hypervisorlaunchtype off` и перезагрузитесь. WSL2 и Docker в это время не работают. Вернуть:
`bcdedit /set hypervisorlaunchtype auto` и перезагрузка. Если диск зашифрован BitLocker, заранее сохраните ключ восстановления.

14.12.2026: с выключенным гипервизором отказ тот же, значит из Windows напряжение не меняется. Остаётся смещение,
которое применяет сам BIOS: `bios-undervolt.ps1 -Offset 30 -Apply` пишет −30 мВ в `Cluster 0 Voltage Offset` и
`E-core L2 Voltage Offset` (не больше 50 мВ, убрать: `-Offset 0 -Apply`). Проверка: HWiNFO, строки «Смещения напряжения».
