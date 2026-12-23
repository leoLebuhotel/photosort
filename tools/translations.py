"""Checks that every text shown by the app has its French translation, with the same values inside.
The compiler lists the texts (a folder of .stringsdata files).   python3 translations.py FOLDER fr.lproj/Localizable.strings"""
import json
import re
import subprocess
import sys
from pathlib import Path

keys = {x["key"] for f in Path(sys.argv[1]).glob("*.stringsdata") for l in json.loads(f.read_text(encoding="utf-8")).get("tables", {}).values() for x in l}
fr = json.loads(subprocess.run(["plutil", "-convert", "json", "-o", "-", sys.argv[2]], capture_output=True, text=True, check=True).stdout)
values = lambda s: sorted(re.findall(r"%(?:\d+\$)?(@|lld|lf|%)", s))
wordless = lambda s: not re.search(r"[A-Za-z]{2}", re.sub(r"%(lld|@|lf)", "", s))
missing = sorted(k for k in keys if k not in fr and not wordless(k))
wrong = sorted(k for k in fr if values(k) != values(fr[k]))
unused = sorted(k for k in fr if k not in keys)
for title, l in (("Not translated", missing), ("Different values", wrong), ("No longer used", unused)):
    for k in l:
        print(f"{title}: {k!r}")
sys.exit(bool(missing or wrong))
