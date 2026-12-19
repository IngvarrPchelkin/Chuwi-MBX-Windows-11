# Файлы для экспериментов с BIOS

Каждый файл меняет **одну** настройку. Импорт через SCEWIN, порядок действий и откат описаны в документе эксперимента. Файлы подходят только к CHUWI MiniBook X N150 с BIOS DNN20A V2.51 (`HIICrc32= 77BBF3FA`). Ни один из них на ноутбуке ещё не импортировался.

## AC Loadline ядер процессора ([шаг 12](../../docs/12-ac-loadline.md))

Настройка `AC Loadline` (Token `23C`, Offset `132`, ширина 2 байта). Единица: 1/100 мОм, 0 = заводское значение (AUTO).

| Файл | Значение | SHA-256 |
|---|---|---|
| [`ia_acll_450.txt`](ia_acll_450.txt) | 450 (4,50 мОм) | `c851ff33651115ea35f44e415c0bc4ec571ce7d99229cf32f1cb130d87e724e1` |
| [`ia_acll_400.txt`](ia_acll_400.txt) | 400 (4,00 мОм) | `bce34715aacc5d3ad524a38e752343aba5f37f9b15ef718656c039738cf50392` |
| [`ia_acll_350.txt`](ia_acll_350.txt) | 350 (3,50 мОм) | `f74e2721e58b510b207db8550ccba8d33dc6d746cb91d57b6b96a23a0cff4f26` |
| [`ia_acll_300.txt`](ia_acll_300.txt) | 300 (3,00 мОм) | `ee0e750d8e4f59d0398966daf263ccbcfc27f72f3da2b4ffb4052c23e595cbc7` |
| [`ia_acll_restore.txt`](ia_acll_restore.txt) | 0 (AUTO, заводское) | `90e7f71563966f81a7b775dfaa81d00e27255653166f31265f5efdf815f05e91` |

Проверить файл перед импортом (PowerShell, в папке с SCEWIN):

```powershell
Get-FileHash .\ia_acll_450.txt -Algorithm SHA256
```

Если хеш не совпал с таблицей, файл не импортируйте: его изменили или он скачался с ошибкой (например, GitHub или редактор поменял переводы строк). Скачивайте файл кнопкой **Download raw file** на странице файла.
