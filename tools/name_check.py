"""Is every class, function and field the mod uses in this game EXE? Names only: it doesn't start the game.

Usage: python tools/name_check.py <ff7rebirth_.exe> [more EXEs]
The names come from main.lua; UE4SS's own calls and Lua's are left out. A name made only for the probe build counts too.
"""
import mmap
import re
import sys
from pathlib import Path

LUA = (Path(__file__).resolve().parent.parent / "ue4ss" / "NaturalChatter" / "Scripts" / "main.lua").read_text(encoding="utf-8")
CODE = re.sub(r"--[^\n]*", "", LUA)
OWN = {"IsValid", "GetAddress", "GetClass", "GetFName", "GetFullName", "ToString"}
FIELDS = ["AttachChildren", "AttenuationSettings", "AttenuationShapeExtents", "CapsuleComponent", "DistanceAlgorithm", "FalloffDistance",
          "PlayerCameraManager", "RootComponent", "ViewTarget", "bPlayingCutScene", "bSpatialize", "dBAttenuationAtMax", "FalloffMode"]


def names():
    found = set(re.findall(r":([A-Z]\w+)\(", CODE)) - OWN
    for path in re.findall(r'"/Script/([\w.:]+)"', CODE):
        found |= {part.removeprefix("Default__") for part in re.split(r"[.:]", path)} - {""}
    missing = [f for f in FIELDS if f not in CODE]
    assert not missing, f"no longer in main.lua: {missing}"
    return sorted(found | set(FIELDS))


def has(data, name):
    # Unreal keeps a class with its C++ letter (UKismetSystemLibrary, ACharacter) and a module as /Script/Name.
    for stored in (name, "U" + name, "A" + name, "/Script/" + name):
        for text in (b"\0" + stored.encode() + b"\0", b"\0" + stored.encode("utf-16-le") + b"\0\0"):
            if data.find(text) >= 0:
                return True
    return False


bad = False
for exe in sys.argv[1:]:
    with open(exe, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
        wanted = names()
        gone = [n for n in wanted if not has(data, n)]
    bad = bad or bool(gone)
    print(f"{len(wanted) - len(gone)} of {len(wanted)} names", "missing: " + ", ".join(gone) if gone else "all found", "|", exe)
sys.exit(bad)
