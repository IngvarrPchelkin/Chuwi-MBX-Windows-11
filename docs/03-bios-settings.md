# 3. Какие настройки BIOS менять и где они находятся

Перед этим шагом BIOS должен быть разблокирован ([шаг 1](01-bios-unlock.md)).

## Как пользоваться меню BIOS

- Стрелки — перемещение, **Enter** — открыть раздел или выбрать значение, **Esc** — назад.
- Числовое значение: выделить пункт, набрать число, Enter.
- **F10** → Yes — сохранить и перезагрузиться. **F9** — заводские значения. **Esc** на главном экране → Discard — выйти без сохранения.
- Пункты бывают ниже края экрана, поэтому пролистывайте разделы до конца.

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

## Что не трогать

Эти разделы и пункты могут сделать ноутбук незапускаемым или нестабильным:
- **Firmware Configuration** (`2F7`) = Test. Значение необычное, но оно заводское. Не меняйте.
- **Всё в VR Settings** (IccMax, Loadline, TDC) — питание процессора.
- **BCLK**, **CPU Flex Ratio Override**, **Overclocking Lock**, **Voltage Offset / Override**. Андервольт из Windows на N150 не поддерживается (HWiNFO: «Смещение напряжения — Не поддерживается»). По справке BIOS к `UnderVolt Protection` андервольт из самого BIOS может быть разрешён (OverClocking Feature `286B`, Cluster 0 Voltage Offset `3B2`, Offset Prefix `3B3`), но мы это не проверяли. Неудачное значение может не дать ноутбуку загрузиться.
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

После этого напряжение задаётся из [значка](10-charge-limit.md#андервольт) и сбрасывается перезагрузкой. **Смещение
напряжения в самом BIOS не задавайте:** неудачное значение там переживает перезагрузку, и без программатора ноутбук
можно не восстановить. Мы эти флаги ещё не меняли и не знаем, хватит ли их на этой прошивке. Отключение
`UnderVolt Protection` также снимает защиту от атак через напряжение (Plundervolt).
