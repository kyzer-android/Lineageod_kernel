#!/usr/bin/env python3
"""Vérifie que les modules .ko de la ROM peuvent se charger sur un kernel recompilé.

Avec CONFIG_MODVERSIONS, chaque module contient la liste des symboles qu'il
utilise, avec une somme de contrôle (CRC) par symbole. Au chargement, le kernel
compare ces CRC aux siens et refuse le module s'ils diffèrent. On fait ici la
même comparaison, avant de flasher.

Code retour : 0 si tous les modules sont compatibles, 1 sinon.
"""
import argparse
import struct
import sys
from pathlib import Path

# struct modversion_info (arm64) : CRC sur 8 octets, puis nom sur 56 octets
VERSION_ENTRY = struct.Struct("<Q56s")
KSYMTAB_PREFIX = "__ksymtab_"
MAX_SHOWN = 40


def read_sections(data):
    """Renvoie {nom de section: contenu} pour un fichier ELF 64 bits little-endian."""
    if data[:6] != b"\x7fELF\x02\x01":
        raise ValueError("ce n'est pas un ELF 64 bits little-endian")
    table_offset, = struct.unpack_from("<Q", data, 0x28)
    entry_size, count, names_index = struct.unpack_from("<HHH", data, 0x3A)

    headers = []
    for i in range(count):
        name, _type, _flags, _addr, offset, size = struct.unpack_from(
            "<IIQQQQ", data, table_offset + i * entry_size)
        headers.append((name, offset, size))

    _, names_offset, names_size = headers[names_index]
    names = data[names_offset:names_offset + names_size]
    return {
        names[name:names.index(b"\0", name)].decode(): data[offset:offset + size]
        for name, offset, size in headers
    }


def required_symbols(sections):
    """Symboles dont le module a besoin : {nom: CRC}."""
    content = sections.get("__versions", b"")
    return {
        raw.split(b"\0", 1)[0].decode(): crc & 0xFFFFFFFF
        for crc, raw in VERSION_ENTRY.iter_unpack(content)
    }


def exported_names(sections):
    """Noms des symboles que le module fournit aux autres modules."""
    content = sections.get("__ksymtab_strings", b"")
    return {name.decode() for name in content.split(b"\0") if name}


def kernel_symbols(symvers_path, system_map_path):
    """Symboles réellement exportés par le kernel : {nom: CRC}.

    Module.symvers donne les CRC, mais liste aussi des symboles retirés par
    CONFIG_TRIM_UNUSED_KSYMS. System.map, tiré du kernel final, dit lesquels
    sont vraiment présents.
    """
    present = {
        line.rsplit(" ", 1)[-1][len(KSYMTAB_PREFIX):]
        for line in system_map_path.read_text().splitlines()
        if f" {KSYMTAB_PREFIX}" in line
    }
    symbols = {}
    for line in symvers_path.read_text().splitlines():
        crc, name, owner = line.split("\t")[:3]
        if owner == "vmlinux" and name in present:
            symbols[name] = int(crc, 16)
    return symbols


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--symvers", type=Path, required=True,
                        help="Module.symvers du nouveau kernel")
    parser.add_argument("--system-map", type=Path, required=True,
                        help="System.map du nouveau kernel")
    parser.add_argument("--modules", type=Path, nargs="+", required=True,
                        help="dossiers contenant les .ko de la ROM")
    args = parser.parse_args()

    kernel = kernel_symbols(args.symvers, args.system_map)
    if not kernel:
        sys.exit("ERREUR : aucun symbole exporté trouvé dans Module.symvers et System.map")

    # Un même module peut exister aux deux endroits : on vérifie chaque exemplaire
    modules = {}
    provided = set()
    for folder in args.modules:
        files = sorted(folder.rglob("*.ko"))
        if not files:
            sys.exit(f"ERREUR : aucun module dans {folder}")
        for path in files:
            sections = read_sections(path.read_bytes())
            modules[path] = required_symbols(sections)
            provided |= exported_names(sections)

    checked = 0
    problems = []
    for path, needed in modules.items():
        if not needed:
            problems.append(f"{path.name} : pas de table __versions")
        for name, crc in needed.items():
            checked += 1
            if name in kernel:
                if kernel[name] != crc:
                    problems.append(f"{path.name} : {name} a changé "
                                    f"({crc:#010x} -> {kernel[name]:#010x})")
            elif name not in provided:
                problems.append(f"{path.name} : {name} n'est plus exporté")

    print(f"{len(modules)} fichiers .ko, {checked} symboles comparés, "
          f"{len(kernel)} symboles exportés par le kernel")
    if problems:
        print(f"\nINCOMPATIBLE : {len(problems)} problème(s)")
        for problem in problems[:MAX_SHOWN]:
            print("  -", problem)
        if len(problems) > MAX_SHOWN:
            print(f"  ... et {len(problems) - MAX_SHOWN} autres")
        print("\nNe flashe pas ce boot.img seul : ces modules seraient refusés.")
        return 1
    print("COMPATIBLE : tous les modules de la ROM acceptent ce kernel.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
