#!/usr/bin/env python3
"""Достаёт прошивку контроллера (EC) из официального образа BIOS CHUWI MiniBook X N150.

Использование:
    python extract_ec.py DNN20V2.50_ZW.rom ec_n150_v018.bin

Образ BIOS берётся из официального пакета DNN20V2.50 (см. docs/13-ec-charge-pause.md).
Прошивка EC лежит в нём по смещению 0xEC0000 и занимает 128 КБ.
Скрипт ничего не прошивает и не обращается к железу: он только копирует байты из файла.
"""
import hashlib
import sys

EC_OFFSET = 0xEC0000
EC_SIZE = 0x20000
KNOWN = {
    "bfcd162fd05588a87df318eefa3df8822bc2e4a0ae3a02c2c6f121d4878b814d":
        "EC V0.18 из пакета DNN20V2.50 (2024-11-21)",
}


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    rom = open(sys.argv[1], "rb").read()
    if len(rom) != 0x1000000:
        print("Ожидался образ BIOS размером 16 МБ, получено %d байт" % len(rom))
        return 1
    ec = rom[EC_OFFSET:EC_OFFSET + EC_SIZE]
    if ec[0x50:0x56] != b"ITE EC":
        print("По смещению 0xEC0050 нет подписи 'ITE EC': это другой образ BIOS")
        return 1
    digest = hashlib.sha256(ec).hexdigest()
    open(sys.argv[2], "wb").write(ec)
    print("Записано %d байт в %s" % (len(ec), sys.argv[2]))
    print("SHA-256:", digest)
    print("Образ:", KNOWN.get(digest, "неизвестен, адреса из документации могут не совпасть"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
