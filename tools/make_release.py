"""Build the release zip, laid out to extract into the game folder. Prints its hash and contents.

Usage: python tools/make_release.py <version> <folder with NaturalChatter_x10noduck_P.pak/.ucas/.utoc> <README for the zip>
       <out folder>
"""
import hashlib
import json
import sys
import zipfile
from pathlib import Path

NAME = "NaturalChatter"
MOD, PAGE, PAKS = f"End/Binaries/Win64/ue4ss/Mods/{NAME}/", f"End/Mods/{NAME}/", "End/Content/Paks/~mods/"


def main():
    version, package, readme, out = sys.argv[1:]
    repo = Path(__file__).resolve().parent.parent
    mod = repo / "ue4ss" / NAME
    settings = (mod / "Scripts" / "default_ini.lua").read_text(encoding="utf-8").split("return [[\n")[1].split("]]")[0]
    for line in ("enabled = 1", "range_m = 10", "crowd_range_m = 4", "probe = 0", "log = 0", "cost = 0", "fresh = 1"):
        if line not in settings.split("\n"):
            raise SystemExit("default_ini.lua is not the players' version: no line " + repr(line))
    page = repo / "page" / "reFramework.json"
    if not version.startswith(json.loads(page.read_text(encoding="utf-8"))["version"]):
        raise SystemExit("reFramework.json has another version")
    files = [(mod / "enabled.txt", MOD + "enabled.txt")]
    files += [(path, MOD + "Scripts/" + path.name) for path in sorted((mod / "Scripts").glob("*.lua"))]
    files += [(page, PAGE + "reFramework.json")]
    files += [(Path(package) / f"{NAME}_x10noduck_P.{e}", f"{PAKS}{NAME}_x10noduck_P.{e}") for e in ("pak", "ucas", "utoc")]
    files += [(Path(readme), f"README-{NAME}.txt"), (repo / "LICENSE", f"LICENSE-{NAME}.txt"),
              (repo / "CHANGELOG.md", f"CHANGELOG-{NAME}.md")]
    target = Path(out) / f"{NAME}-v{version}.zip"
    if target.exists():
        raise SystemExit("there already: %s" % target)
    target.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as z:
        for source, path in files:
            z.write(source, path)
        z.writestr(PAGE + NAME + ".ini", settings.replace("\n", "\r\n"))   # reLink needs it beside the page
    print(target, target.stat().st_size, hashlib.sha256(target.read_bytes()).hexdigest())
    with zipfile.ZipFile(target) as z:
        for i in z.infolist():
            print("%8d  %s" % (i.file_size, i.filename))


if __name__ == "__main__":
    main()
