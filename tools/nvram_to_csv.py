#!/usr/bin/env python3
"""Convert an AMISCE/SCEWIN nvram.txt export into a CSV table.

Usage:
    python nvram_to_csv.py nvram.txt settings.csv

Columns: token, offset, width, question, current, default, options, help.
For option lists the current value is the entry marked with "*".
"""
import csv
import re
import sys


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


def main(src, dst):
    with open(src, encoding="latin-1") as fh:
        text = fh.read().replace("\r\n", "\n")
    blocks = [b for b in re.split(r"\n\s*\n", text) if "Setup Question" in b]
    rows = [r for r in (parse_block(b) for b in blocks) if r["token"]]
    with open(dst, "w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)
    print(f"{len(rows)} settings -> {dst}")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
