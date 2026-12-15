#!/usr/bin/env python3
"""Convert an AMISCE/SCEWIN nvram.txt export into an Excel or CSV table.

Usage / Запуск:
    python nvram_to_csv.py nvram.txt settings.xlsx    # таблица для Excel
    python nvram_to_csv.py nvram.txt settings.csv     # CSV (разделитель - запятая)

Columns: token, offset, width, question, current, default, options, help.
For option lists the current value is the entry marked with "*".

Скрипт только читает nvram.txt и создаёт новый файл. BIOS и настройки Windows не меняет.
Нужен только Python 3, дополнительные пакеты не нужны.
"""
import csv
import re
import sys
import zipfile
from xml.sax.saxutils import escape

# ширина столбцов Excel в символах
WIDTHS = {"token": 8, "offset": 8, "width": 7, "question": 44, "current": 22,
          "default": 22, "options": 50, "help": 90}


def clean(value):
    return value.split("\t//")[0].strip()


def parse_block(block):
    fields = {}
    options = []
    current = None
    in_options = False
    for line in block.splitlines():
        if in_options and line.startswith((" ", "\t")) and "[" in line:
            raw = clean(line)
            if raw.startswith("*"):
                current = raw[1:].strip()
                raw = current
            options.append(raw)
            continue
        in_options = False
        key, sep, value = line.partition("=")
        if not sep:
            continue
        key = key.strip()
        value = clean(value)
        if key == "Options":
            in_options = True
            if value.startswith("*"):
                value = value[1:].strip()
                current = value
            options.append(value)
        else:
            fields[key] = value
    if current is None:
        current = fields.get("Value", "")
    return {
        "token": fields.get("Token", ""),
        "offset": fields.get("Offset", ""),
        "width": fields.get("Width", ""),
        "question": fields.get("Setup Question", ""),
        "current": current,
        "default": fields.get("BIOS Default", ""),
        "options": " | ".join(options),
        "help": fields.get("Help String", ""),
    }


def column(index):
    """0 -> A, 1 -> B ..."""
    return chr(ord("A") + index)


def write_xlsx(dst, rows):
    """Минимальный .xlsx без сторонних пакетов: шапка закреплена, есть фильтр и перенос строк."""
    names = list(rows[0].keys())

    def cell(col, row, text, style):
        # все значения пишем как текст, чтобы Excel не превращал "286B" или "00" в числа
        text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", text)[:32000]
        return (f'<c r="{column(col)}{row}" s="{style}" t="inlineStr">'
                f'<is><t xml:space="preserve">{escape(text)}</t></is></c>')

    lines = ['<row r="1">' + "".join(cell(c, 1, n, 1) for c, n in enumerate(names)) + "</row>"]
    for r, item in enumerate(rows, start=2):
        lines.append(f'<row r="{r}">' + "".join(cell(c, r, item[n], 2) for c, n in enumerate(names)) + "</row>")

    last = f"{column(len(names) - 1)}{len(rows) + 1}"
    main_ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    rel_ns = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    pkg_ns = "http://schemas.openxmlformats.org/package/2006"
    kind = "application/vnd.openxmlformats-officedocument.spreadsheetml"
    cols = "".join(f'<col min="{i}" max="{i}" width="{WIDTHS[n]}" customWidth="1"/>'
                   for i, n in enumerate(names, start=1))
    parts = {
        "[Content_Types].xml":
            f'<Types xmlns="{pkg_ns}/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            f'<Override PartName="/xl/workbook.xml" ContentType="{kind}.sheet.main+xml"/>'
            f'<Override PartName="/xl/worksheets/sheet1.xml" ContentType="{kind}.worksheet+xml"/>'
            f'<Override PartName="/xl/styles.xml" ContentType="{kind}.styles+xml"/></Types>',
        "_rels/.rels":
            f'<Relationships xmlns="{pkg_ns}/relationships">'
            f'<Relationship Id="rId1" Type="{rel_ns}/officeDocument" Target="xl/workbook.xml"/></Relationships>',
        "xl/workbook.xml":
            f'<workbook xmlns="{main_ns}" xmlns:r="{rel_ns}">'
            '<sheets><sheet name="BIOS" sheetId="1" r:id="rId1"/></sheets>'
            '<definedNames><definedName name="_xlnm._FilterDatabase" localSheetId="0" hidden="1">'
            f"BIOS!$A$1:${column(len(names) - 1)}${len(rows) + 1}</definedName></definedNames></workbook>",
        "xl/_rels/workbook.xml.rels":
            f'<Relationships xmlns="{pkg_ns}/relationships">'
            f'<Relationship Id="rId1" Type="{rel_ns}/worksheet" Target="worksheets/sheet1.xml"/>'
            f'<Relationship Id="rId2" Type="{rel_ns}/styles" Target="styles.xml"/></Relationships>',
        "xl/styles.xml":
            f'<styleSheet xmlns="{main_ns}">'
            '<fonts count="2"><font><sz val="10"/><name val="Calibri"/></font>'
            '<font><b/><sz val="10"/><name val="Calibri"/></font></fonts>'
            '<fills count="3"><fill><patternFill patternType="none"/></fill>'
            '<fill><patternFill patternType="gray125"/></fill>'
            '<fill><patternFill patternType="solid"><fgColor rgb="FFD9E1F2"/></patternFill></fill></fills>'
            '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
            '<cellStyleXfs count="1"><xf/></cellStyleXfs>'
            '<cellXfs count="3"><xf/>'
            '<xf fontId="1" fillId="2" applyFont="1" applyFill="1"/>'
            '<xf applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf></cellXfs>'
            '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>',
        "xl/worksheets/sheet1.xml":
            f'<worksheet xmlns="{main_ns}">'
            '<sheetViews><sheetView workbookViewId="0">'
            '<pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
            f'<sheetFormatPr defaultRowHeight="13"/><cols>{cols}</cols>'
            f'<sheetData>{"".join(lines)}</sheetData><autoFilter ref="A1:{last}"/></worksheet>',
    }
    with zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as book:
        for name, body in parts.items():
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))  # одинаковый вход - одинаковый файл
            info.compress_type = zipfile.ZIP_DEFLATED
            book.writestr(info, '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' + body)


def main(src, dst):
    with open(src, encoding="latin-1") as fh:
        text = fh.read().replace("\r\n", "\n")
    blocks = [b for b in re.split(r"\n\s*\n", text) if "Setup Question" in b]
    rows = [r for r in (parse_block(b) for b in blocks) if r["token"]]
    if not rows:
        sys.exit("В файле не найдено ни одной настройки. Это точно выгрузка SCEWIN?")
    if dst.lower().endswith(".xlsx"):
        write_xlsx(dst, rows)
    else:
        with open(dst, "w", newline="", encoding="utf-8") as fh:
            writer = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
            writer.writeheader()
            writer.writerows(rows)
    print(f"{len(rows)} settings -> {dst}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
