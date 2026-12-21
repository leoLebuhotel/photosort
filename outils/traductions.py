"""Vérifie que chaque texte affiché par l'app a sa traduction française, avec les mêmes valeurs à l'intérieur.
Les textes sont relevés par le compilateur (dossier de fichiers .stringsdata).   python3 traductions.py DOSSIER fr.lproj/Localizable.strings"""
import json
import re
import subprocess
import sys
from pathlib import Path

cles = {x["key"] for f in Path(sys.argv[1]).glob("*.stringsdata") for l in json.loads(f.read_text(encoding="utf-8")).get("tables", {}).values() for x in l}
fr = json.loads(subprocess.run(["plutil", "-convert", "json", "-o", "-", sys.argv[2]], capture_output=True, text=True, check=True).stdout)
valeurs = lambda s: sorted(re.findall(r"%(?:\d+\$)?(@|lld|lf|%)", s))
sans_mots = lambda s: not re.search(r"[A-Za-z]{2}", re.sub(r"%(lld|@|lf)", "", s))
manque = sorted(k for k in cles if k not in fr and not sans_mots(k))
faux = sorted(k for k in fr if valeurs(k) != valeurs(fr[k]))
vieux = sorted(k for k in fr if k not in cles)
for titre, l in (("Sans traduction", manque), ("Valeurs différentes", faux), ("Ne sert plus", vieux)):
    for k in l:
        print(f"{titre} : {k!r}")
sys.exit(bool(manque or faux))
