#!/usr/bin/env python3
"""Testhilfe: kopiert ein Artefakt und hängt präparierte Einträge an (Gerätedateien lassen sich nur so ohne root bauen).

Aufruf: tarmit.py <quelle.tar.gz> <ziel.tar.gz> <tag> [<art>:<name>[:<linkziel>]]...
art: fifo, char, block, hard, sym
"""
import io
import re
import sys
import tarfile

ARTEN = {"fifo": tarfile.FIFOTYPE, "char": tarfile.CHRTYPE, "block": tarfile.BLKTYPE,
         "hard": tarfile.LNKTYPE, "sym": tarfile.SYMTYPE}
quelle, ziel, tag, *eintraege = sys.argv[1:]
with tarfile.open(quelle) as alt, tarfile.open(ziel, "w:gz") as neu:
    for m in alt.getmembers():
        daten = alt.extractfile(m).read() if m.isfile() else None
        if m.name == "./.deploy-kit/RELEASE":
            daten = re.sub(rb"(?m)^tag=.*$", b"tag=" + tag.encode(), daten)
            m.size = len(daten)
        neu.addfile(m, None if daten is None else io.BytesIO(daten))
    for e in eintraege:
        art, name, *link = e.split(":")
        m = tarfile.TarInfo(name)
        m.type, m.linkname = ARTEN[art], link[0] if link else ""
        m.devmajor, m.devminor = 1, 3
        neu.addfile(m)
