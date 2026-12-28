"""Offline tests: the settings, main.lua against a mock game, reLink's page and the data spec generator.
Run: python tests/run_tests.py"""
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "ue4ss" / "NaturalChatter" / "Scripts"
OLD = (ROOT / "tests" / "settings-1.1.0.txt").read_text(encoding="utf-8")   # as 1.0.0 and 1.1.0 had it


def lua():
    from lupa import LuaRuntime
    rt = LuaRuntime(unpack_returned_tuples=True)
    rt.execute(f'package.path = [[{SCRIPTS.as_posix()}/?.lua;]] .. package.path')
    return rt, rt.eval('(require("logic"))')


class Logic(unittest.TestCase):
    def setUp(self):
        self.rt, self.logic = lua()

    def test_defaults_and_parse(self):
        s = self.logic.parse_settings("# c\nown_curve = 0\nfull_cm = 250\nmob_gain = 5\nunknown = 3\nsilent_cm = 100\n")
        self.assertFalse(s.own_curve)
        self.assertEqual(s.full_cm, 250)
        self.assertEqual(s.mob_gain, 2)          # clamped
        self.assertEqual(s.silent_cm, 251)       # kept above full_cm
        self.assertEqual(s.hear_from, "character")

    def test_shipped_settings_parse(self):
        s = self.logic.parse_settings(self.rt.eval('(require("default_ini"))'))
        for key, value in self.logic.DEFAULTS.items():       # the file and the built-in defaults say the same
            self.assertEqual(s[key], True if key == "fresh" else value, key)
        self.assertEqual(tuple(self.logic.asset_range(s)), (200, 800))

    def test_range(self):
        s = self.logic.parse_settings("")
        self.assertEqual(tuple(self.logic.asset_range(s)), (200, 800))          # default 10 m
        s = self.logic.parse_settings("range_m = 7.5\n")
        self.assertEqual(tuple(self.logic.asset_range(s)), (150, 600))
        s = self.logic.parse_settings("range_m = 0\n")
        self.assertEqual(tuple(self.logic.asset_range(s)), (-1, -1))            # the game's own
        s = self.logic.parse_settings("range_m = 15\nasset_inner_cm = 100\n")
        self.assertEqual(tuple(self.logic.asset_range(s)), (100, 1200))         # advanced override wins
        s = self.logic.parse_settings("range_m = 400\n")
        self.assertEqual(s.range_m, 50)

    def test_crowd_range(self):
        L = self.logic
        self.assertEqual(tuple(L.crowd_range(L.parse_settings(""))), (80, 320))               # default 4 m
        self.assertEqual(tuple(L.crowd_range(L.parse_settings("crowd_range_m = 0\n"))), (-1, -1))   # the game's
        self.assertEqual(tuple(L.crowd_range(L.parse_settings("crowd_range_m = -1\n"))), (1, 1))    # silent
        self.assertEqual(tuple(L.crowd_range(L.parse_settings("crowd_range_m = -7\n"))), (1, 1))
        self.assertEqual(L.parse_settings("crowd_range_m = 99\n").crowd_range_m, 50)

    def test_main_compiles(self):
        # main.lua calls the game at load, so only compile it
        rt, _ = lua()
        for name in ("main.lua", "logic.lua", "game_thread_gate.lua", "default_ini.lua"):
            src = (SCRIPTS / name).read_text(encoding="utf-8")
            ok, err = rt.eval("function(s, n) local f, e = load(s, n) return f ~= nil, e end")(src, name)
            self.assertTrue(ok, err)

    def test_range_key(self):
        L = self.logic
        steps = "7.5 10 12.5 15 0"
        self.assertEqual(L.next_range(steps, 10), 12.5)
        self.assertEqual(L.next_range(steps, 15), 0)
        self.assertEqual(L.next_range(steps, 0), 7.5)            # wraps
        self.assertEqual(L.next_range(steps, 11), 7.5)           # not a step: the first
        self.assertEqual(L.next_range("junk", 10), 12.5)         # bad list: the built-in steps
        text = "# head\nrange_m = 10\n\n# x range_m = 3\nrange_key = V\n"
        out = L.set_range_in_text(text, 12.5)
        self.assertEqual(out, "# head\nrange_m = 12.5\n\n# x range_m = 3\nrange_key = V\n")
        self.assertEqual(L.parse_settings(out).range_m, 12.5)
        self.assertEqual(L.set_range_in_text("range_m = 10\r\nlog = 0\r\n", 0), "range_m = 0\r\nlog = 0\r\n")
        self.assertEqual(L.set_range_in_text("[NaturalChatter]\nlog = 0", 7.5), "[NaturalChatter]\nrange_m = 7.5\nlog = 0")
        self.assertEqual(L.range_notice(7.5), "Passer-by voices: heard up to 7.5 m")
        self.assertEqual(L.range_notice(10), "Passer-by voices: heard up to 10 m")
        self.assertEqual(L.range_notice(0), "Passer-by voices: the game's range")

    def test_classify(self):
        c = self.logic.classify
        self.assertEqual(c("SQEXSEADSound /Game/Sound/Voice/US/Field/8300-CORLE/NPC_COSTT/COSTT_NPC_10_0700_3800_00_mma.x"), "mob")
        self.assertEqual(c("SQEXSEADSound /Game/Sound/Voice/US/Field/8300-CORLE/MeetupQuest/QST_03/a_mfa.a"), "mob")
        self.assertEqual(c("SQEXSEADSound /Game/Sound/Voice/US/Field/2400/PV_X/C2410_MAIN_0200_0100_00_snk.x"), "cast")
        self.assertEqual(c("SQEXSEADSound /Game/Sound/Voice/US/Cut/1900/EV_X_1/C1910_0600_00_cld.x"), "cut")
        self.assertEqual(c("SQEXSEADSound /Game/Sound/Voice/US/Character/Mob/VO_MB0000_00_Boy_Standard_voice_03.x"), "mob")
        self.assertEqual(c("SQEXSEADSound /Game/Sound/Voice/US/Resident/CardGame/CARDG_QST_08_0100_0100_00_shd.x"), "mob")
        self.assertEqual(c("SQEXSEADSound /Game/Sound/SE/Field/foot.x"), "other")
        self.assertEqual(c(None), "other")

    def test_gain_curve(self):
        s = self.logic.parse_settings("full_cm = 300\nsilent_cm = 1500\nfloor = 0\nmob_gain = 1\n")
        g = self.logic.gain
        self.assertEqual(g(0, s), 1)
        self.assertEqual(g(300, s), 1)
        self.assertEqual(g(1500, s), 0)
        mid = g(900, s)
        self.assertAlmostEqual(mid, 10 ** (-20 / 20), places=4)   # halfway = -20 dB
        self.assertTrue(g(400, s) > g(800, s) > g(1400, s))
        s2 = self.logic.parse_settings("mob_gain = 0.5\n")
        self.assertAlmostEqual(g(0, s2), 1)            # face to face: full volume
        self.assertAlmostEqual(g(600, s2), 0.5 * g(600, s))   # from twice full_cm: mob_gain applies


def relink_reads(text):
    """The page's values as reLink 2.1.3 reads them (src/Ini.cpp). An error there takes the page off its list."""
    page = json.loads((ROOT / "page" / "reFramework.json").read_text(encoding="utf-8"))
    out, inside = {}, False
    lines = {}
    for line in text.replace("\r\n", "\n").split("\n"):
        clean = line.strip(" \t")
        if not clean or clean[0] in ";#":
            continue
        if clean[0] == "[":
            inside = clean[1:clean.index("]")].strip().lower() == page["config"]["section"].lower()
        elif inside and "=" in line:
            key, value = line.split("=", 1)
            assert key.strip().lower() not in lines, "duplicate INI key"
            lines[key.strip().lower()] = re.split("[;#]", value)[0].strip(" \t")
    for row in page["settings"]:
        value, default = lines.get(row["id"].lower()), row["default"]
        if value is None:
            out[row["id"]] = default
        elif isinstance(default, bool):
            assert value.lower() in ("1", "0", "true", "false"), (row["id"], value)
            out[row["id"]] = value.lower() in ("1", "true")
        elif "min" in row:
            assert re.fullmatch(r"[+-]?[0-9]*\.?[0-9]*", value) and re.search("[0-9]", value), (row["id"], value)
            steps = (float(value) - row["min"]) / row["step"]
            assert steps == int(steps) and row["min"] <= float(value) <= row["max"], (row["id"], value)
            out[row["id"]] = float(value)
        elif "choices" in row:
            assert value in row["choices"], (row["id"], value)
            out[row["id"]] = value
        else:
            assert len(value) <= 24, (row["id"], value)
            out[row["id"]] = value
    return out


class Main(unittest.TestCase):
    """main.lua in a mock game (tests/mock.lua), in a folder laid out as the game's."""
    MOB, LOOK = "Resident/Voice_Talk_Mob_Attenuation", "Character/Voice_Mob_Look_Attenuation"

    def setUp(self):
        self.rt = None
        tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(tmp.cleanup)
        self.end = pathlib.Path(tmp.name) / "End"

    def start(self, change="", ini=None, copy=None, old=None, lua="", folder=True, again=False):
        """Start the game. change: "key=value ..." in the shipped file, taken as one the mod has seen."""
        from lupa import LuaRuntime
        self.mod = self.end / "Binaries/Win64/ue4ss/Mods/NaturalChatter"
        self.ini = self.end / "Mods/NaturalChatter/NaturalChatter.ini"
        if not again:
            shutil.rmtree(self.end, ignore_errors=True)
            shutil.copytree(SCRIPTS, self.mod / "Scripts")
            if folder:
                self.ini.parent.mkdir(parents=True)
            if ini is None:
                ini = self.shipped()
                if change:
                    ini = ini.replace("fresh = 1", "fresh = 0")
                    for pair in change.split():
                        key, value = pair.split("=")
                        ini, n = re.subn(rf"(?m)^{key} = [^\r\n]*", f"{key} = {value}", ini)
                        self.assertEqual(n, 1)
            if ini is not False and folder:
                self.ini.write_bytes(ini.encode("utf-8"))
            for name, text in (("settings-copy.ini", copy), ("settings.txt", old)):
                if text is not None:
                    (self.mod / name).write_bytes(text.encode("utf-8"))
        self.rt = LuaRuntime(unpack_returned_tuples=True)
        self.rt.execute((ROOT / "tests" / "mock.lua").read_text(encoding="utf-8"))
        self.rt.execute(lua)
        self.rt.execute(f'package.path = [[{(self.mod / "Scripts").as_posix()}/?.lua]]')
        self.rt.execute(f'dofile([[{(self.mod / "Scripts" / "main.lua").as_posix()}]])')
        self.W = self.rt.globals().W
        return self.W

    @staticmethod
    def shipped():
        return lua()[0].eval('(require("default_ini"))').replace("\n", "\r\n")

    def played(self, *args, **kw):
        W = self.start(*args, **kw)
        W.load()
        W.run(6)
        return W

    def d(self, path):
        return tuple(self.W.distances(path))

    def read(self):
        return self.ini.read_bytes().decode("utf-8")

    def page(self, key, value):
        """What reLink does when the player changes a row: only the value is replaced."""
        text, n = re.subn(rf"(?m)^{key} *= *[^\r\n]*", f"{key} = {value}", self.read())
        self.assertEqual(n, 1)
        self.ini.write_bytes(text.encode("utf-8"))
        relink_reads(text)

    def test_first_install(self):
        W = self.played()
        self.assertEqual(self.read(), self.shipped().replace("fresh = 1", "fresh = 0"))
        self.assertEqual((self.d(self.MOB), self.d(self.LOOK)), ((200, 800), (80, 320)))
        self.assertEqual((W.listener.yaw, W.listener.roll, W.panned(self.MOB), W.panned(self.LOOK)), (0, 0, True, True))
        relink_reads(self.read())

    def test_update_from_settings_txt(self):
        old = OLD
        for a, b in (("range_m = 10\n", "range_m = 12.3   # mine\n"), ("facing = cloud", "facing = camera"),
                     ("listener_on_player = 1", "listener_on_player = 0"), ("range_key = V", "range_key =")):
            self.assertIn(a, old)
            old = old.replace(a, b, 1)
        W = self.played(old=old)
        got = relink_reads(self.read())
        self.assertEqual((got["range_m"], got["listener_facing"], got["hear_from"], got["range_key"]),
                         (12.5, "Camera", "Camera", "none"))
        self.assertEqual((self.d(self.MOB), W.listener, W.binds["V"]), ((250, 1000), None, None))
        self.assertEqual((self.mod / "settings.txt").read_text(encoding="utf-8"), old)       # untouched

    def test_the_next_update_keeps_the_players_settings(self):
        W = self.played(old=OLD)
        W.menu_open = True
        self.page("range_m", 7.5)
        self.page("hear_from", "Camera")
        W.run(1.2)
        self.ini.write_bytes(self.shipped().replace("crowd_range_m = 4", "crowd_range_m = 6").encode("utf-8"))   # an update,
        W = self.start(again=True)                                                          # and a change by hand in it
        got = relink_reads(self.read())
        self.assertEqual((got["range_m"], got["hear_from"], got["crowd_range_m"]), (7.5, "Camera", 6))
        self.assertIn("fresh = 0", self.read())

    def test_everything_back_to_the_defaults_stays_so(self):
        W = self.played("range_m=7.5")
        W.load(True)                                          # the title screen, where the mod doesn't look
        self.page("range_m", 10)
        self.start(again=True)
        self.assertEqual(relink_reads(self.read())["range_m"], 10)

    def test_a_change_by_hand_keeps_the_page(self):
        self.start(ini="[NaturalChatter]\nenabled = yes\nhear_from = camera\nlistener_facing = center\nrange_m = 99\n"
                       "crowd_range_m = 2.6\n")
        self.assertEqual(relink_reads(self.read()), {"enabled": True, "hear_from": "Camera", "listener_facing": "Centre",
                                                     "range_m": 50, "crowd_range_m": 3, "range_key": "V"})

    def test_missing_file_is_written(self):
        self.played(ini=False)
        self.assertEqual(self.read(), self.shipped().replace("fresh = 1", "fresh = 0"))
        self.assertEqual(self.d(self.MOB), (200, 800))

    def test_without_the_page_folder(self):
        self.played(ini=False, folder=False, old=OLD.replace("range_m = 10\n", "range_m = 15\n"))
        self.assertIn("range_m = 15", (self.mod / "NaturalChatter.ini").read_text(encoding="utf-8"))
        self.assertEqual(self.d(self.MOB), (300, 1200))
        self.W.binds["V"]()
        self.assertIn("range_m = 0", (self.mod / "NaturalChatter.ini").read_text(encoding="utf-8"))

    def test_a_locked_file(self):
        mine = self.shipped().replace("fresh = 1", "fresh = 0").replace("range_m = 10", "range_m = 12.5", 1)
        W = self.start(copy=mine, lua='W.locked = "NaturalChatter.ini"')
        self.assertEqual(self.read(), self.shipped())          # left alone
        W.load()
        W.run(3)
        self.assertEqual(self.d(self.MOB), (250, 1000))
        W.locked = None
        W.load()
        W.run(3)
        self.assertEqual((self.read(), self.d(self.MOB)), (mine, (250, 1000)))
        self.assertEqual((self.mod / "settings-copy.ini").read_bytes().decode("utf-8"), mine)

    def test_a_write_protected_file(self):
        self.start(ini=self.shipped().replace("range_m = 10", "range_m = 15", 1), lua="""
            local open = io.open
            io.open = function(path, how)
                if how == "wb" and path:find("NaturalChatter.ini", 1, true) then return nil, path .. ": Permission denied", 13 end
                return open(path, how)
            end""")
        self.W.load()
        self.W.run(3)
        self.assertEqual(self.d(self.MOB), (300, 1200))
        self.assertIsNone(self.W.binds["V"]())                # nothing to save to, but it still works
        self.assertEqual(self.d(self.MOB), (500, 2000))
        self.W.menu_open = True                               # the one file the page and the mod share: no second one
        self.ini.write_bytes(self.shipped().replace("range_m = 10", "range_m = 7.5", 1).encode("utf-8"))
        self.W.run(1.2)
        self.assertEqual(self.d(self.MOB), (150, 600))

    def test_page_changes_at_once(self):
        W = self.played()
        W.menu_open = True
        self.page("range_m", 15)
        W.run(1.2)
        self.assertEqual((self.d(self.MOB), self.d(self.LOOK)), ((300, 1200), (80, 320)))
        self.page("crowd_range_m", -1)
        W.run(1.2)
        self.assertEqual(self.d(self.LOOK), (1, 1))
        self.page("listener_facing", "Centre")
        W.run(1.2)
        self.assertEqual((W.listener.roll, W.panned(self.MOB), W.panned(self.LOOK)), (90, False, False))
        self.page("listener_facing", "Camera")
        W.run(1.2)
        self.assertEqual((W.listener.roll, W.listener.yaw, W.panned(self.MOB), W.panned(self.LOOK)), (0, 90, True, True))
        for _ in range(2):
            self.page("hear_from", "Camera")
            W.run(1.2)
            self.assertIsNone(W.listener)
            self.page("hear_from", "Character")
            W.run(1.2)
            self.assertIsNotNone(W.listener)
        self.page("enabled", 0)
        W.run(1.2)
        self.assertEqual((self.d(self.MOB), self.d(self.LOOK), W.listener), ((500, 2000), (200, 800), None))
        self.page("enabled", "true")
        W.run(1.2)
        self.assertEqual((self.d(self.MOB), self.d(self.LOOK)), ((300, 1200), (1, 1)))
        self.assertIsNotNone(W.listener)

    def test_centre_only_with_the_mods_listener(self):
        for change, panned in (("listener_facing=Centre", False), ("listener_facing=Centre hear_from=Camera", True),
                               ("listener_facing=Centre range_m=0", False), ("listener_facing=Centre enabled=0", True)):
            W = self.played(change)
            self.assertEqual((W.panned(self.MOB), W.panned(self.LOOK)), (panned, panned), change)

    def test_centre_fades_everyone(self):
        """Without left and right the game doesn't fade a sound at all, so the mod does (measured in the game, 2026-12-28)."""
        W = self.played("listener_facing=Centre")
        mob = W.speaker("COSTT_NPC_10_0100", 600, "Voice_Talk_Mob_Attenuation")
        crowd = W.speaker("VO_MM0000_01", 240, None, "Voice_Mob_Look_Attenuation")   # the crowd's is on the sound itself
        twin = W.speaker("VO_MM0000_01", 80, None, "Voice_Mob_Look_Attenuation")
        story = W.speaker("C2410_MAIN_0600", 600, "Voice_Main_Attenuation")
        W.run(1)
        self.assertAlmostEqual(mob.voice.gain, 0.5)
        self.assertAlmostEqual(crowd.voice.gain, 0.5)
        self.assertEqual((twin.voice.gain, story.voice.gain), (1, 1))
        for x, gain in ((800, 0.25), (1100, 0.001), (2500, 0.001), (150, 1)):
            mob.x = x
            W.run(1)
            self.assertAlmostEqual(mob.voice.gain, gain)

    def test_centre_with_the_games_range(self):
        W = self.played("listener_facing=Centre range_m=0")
        mob = W.speaker("COSTT_NPC_10_0100", 1500, "Voice_Talk_Mob_Attenuation")
        W.run(1)
        self.assertAlmostEqual(mob.voice.gain, 0.5)

    def test_centre_finds_a_new_line_at_once(self):
        """A line is at full volume until it is found: with centre the mod looks every 0.1 s, nearby only."""
        W = self.start("listener_facing=Centre")
        W.load()
        W.run(6, 0.025)
        W.searches, W.wide = 0, 0
        W.run(10, 0.025)
        self.assertGreater(W.searches, 80)
        self.assertLess(W.wide, 25)                          # 30 m around only once a second
        mob = W.speaker("COSTT_NPC_10_0100", 600, "Voice_Talk_Mob_Attenuation")
        crowd = W.speaker("VO_MM0000_01", 240, None, "Voice_Mob_Look_Attenuation")
        W.run(0.2, 0.025)
        self.assertAlmostEqual(crowd.voice.gain, 0.5)
        W.run(0.2, 0.025)
        self.assertAlmostEqual(mob.voice.gain, 0.5)

    def test_other_directions_look_at_nobody(self):
        for change in ("listener_facing=Cloud", "listener_facing=Camera", "listener_facing=Centre hear_from=Camera",
                       "listener_facing=Centre enabled=0"):
            W = self.played(change)
            mob = W.speaker("COSTT_NPC_10_0100", 600, "Voice_Talk_Mob_Attenuation")
            W.run(3, 0.025)
            self.assertEqual((W.searches, mob.voice.gain), (None, 1), change)

    def test_centre_a_conversation_left_behind(self):
        """Its next lines start at full volume at any distance (seen in the game, 2026-12-28), so they have to be found quickly."""
        W = self.start("listener_facing=Centre")
        W.load()
        W.run(8, 0.025)
        mob = W.speaker("COSTT_NPC_10_0200", 900, "Voice_Talk_Mob_Attenuation")
        W.run(1, 0.025)
        for x in range(900, 5000, 100):                      # walked away from, or away with someone who walks
            mob.x = x
            W.run(0.5, 0.025)
        self.assertAlmostEqual(mob.voice.gain, 0.001)
        for _ in range(3):
            mob.voice.playing = False
            W.run(6.3, 0.025)
            mob.voice.gain, mob.voice.playing, mob.voice.Sound.name = 1, True, "COSTT_NPC_10_0300"
            W.run(0.2, 0.025)
            self.assertAlmostEqual(mob.voice.gain, 0.001)
        mob.voice.playing = False
        W.run(25, 0.025)
        W.searches = 0
        W.run(2, 0.025)
        self.assertLess(W.searches, 22)                      # one a look again: the place is forgotten

    def test_centre_a_grunt_from_someone_silent_so_far(self):
        """Grunts hang on the mesh, beside clothes and hair (seen in the game, 2026-12-28); silent people are passed over."""
        W = self.start("listener_facing=Centre")
        W.load()
        crowd = W.speaker("VO_MM0000_01", 240, None, "Voice_Mob_Look_Attenuation")
        on = crowd.Mesh.AttachChildren
        on[2] = None
        W.run(8, 0.025)
        self.assertEqual(crowd.voice.gain, 1)
        on[2] = crowd.voice
        W.run(0.2, 0.025)
        self.assertAlmostEqual(crowd.voice.gain, 0.5)

    def test_centre_chosen_in_the_middle_of_a_line(self):
        W = self.played()
        old = W.speaker("COSTT_NPC_10_0100", 600, "Voice_Talk_Mob_Attenuation")
        W.run(1)
        W.menu_open = True
        self.page("listener_facing", "Centre")
        W.run(2)
        W.menu_open = False
        new = W.speaker("COSTT_NPC_10_0200", 600, "Voice_Talk_Mob_Attenuation")
        W.run(1)
        self.assertEqual(old.voice.gain, 1)                  # it still has the game's fade: not twice
        self.assertAlmostEqual(new.voice.gain, 0.5)
        W.menu_open = True
        self.page("listener_facing", "Cloud")
        W.run(2)
        W.menu_open = False
        new.x = 800
        W.run(1)
        self.assertAlmostEqual(new.voice.gain, 0.25)         # it started without a fade, so the mod goes on to its end
        new.voice.playing = False
        W.run(1)
        W.searches = 0
        W.run(3)
        self.assertEqual(W.searches, 0)

    def test_centre_during_a_scene(self):
        W = self.played("listener_facing=Centre")
        W.cutscene = True
        W.run(2)
        mob = W.speaker("COSTT_NPC_10_0100", 600, "Voice_Talk_Mob_Attenuation")
        W.run(1)
        self.assertIsNone(W.listener)
        self.assertAlmostEqual(mob.voice.gain, 0.5)

    def test_hear_from_around_a_scene(self):
        """Changed while a scene or a conversation has given the listener back: right from the moment they end."""
        W = self.played()
        for away, back in (("cutscene", None), ("no_pawn", None)):
            for value, on in (("Camera", False), ("Character", True)):
                W[away] = True
                W.run(1.2)
                self.assertIsNone(W.listener)
                W.menu_open = True
                self.page("hear_from", value)
                W.run(1.2)
                self.assertIsNone(W.listener)
                W[away], W.menu_open = back, False
                W.run(1.4)
                self.assertEqual(W.listener is not None, on)

    def test_a_change_just_before_the_menu_closes(self):
        W = self.played()
        W.menu_open = True
        W.run(1)
        self.page("range_m", 15)
        W.menu_open = False
        W.run(1.2)
        self.assertEqual(self.d(self.MOB), (300, 1200))

    def test_a_change_at_the_title_screen(self):
        W = self.start()
        W.load(True)
        W.run(3)
        self.assertIsNone(W.title_calls)                      # game calls there have closed the game
        self.page("range_m", 15)
        W.load()
        W.run(3)
        self.assertEqual(self.d(self.MOB), (300, 1200))

    def test_no_file_opened_while_playing(self):
        W = self.played()
        before = W.opened["NaturalChatter.ini"], W.opened["settings-copy.ini"]
        W.run(60)
        self.assertEqual((W.opened["NaturalChatter.ini"], W.opened["settings-copy.ini"]), before)
        W.menu_open = True
        W.run(10)
        self.assertLessEqual(W.opened["NaturalChatter.ini"] - before[0], 11)
        self.assertEqual(W.opened["settings-copy.ini"], before[1])

    def test_key_and_page_agree(self):
        W = self.played()
        self.page("range_m", 12.5)                            # not seen by the mod yet
        W.binds["V"]()
        self.assertIn("15 m", W.notice)
        self.assertEqual((relink_reads(self.read())["range_m"], self.d(self.MOB)), (15, (300, 1200)))
        self.page("crowd_range_m", 6)                         # another row: the key's value stays
        W.menu_open = True
        W.run(1.2)
        self.assertEqual((self.d(self.MOB), self.d(self.LOOK)), ((300, 1200), (120, 480)))
        self.assertEqual((self.mod / "settings-copy.ini").read_bytes(), self.ini.read_bytes())

    def test_turned_off_from_the_start(self):
        W = self.played("enabled=0")
        W.binds["V"]()
        self.assertEqual((self.d(self.MOB), W.listener, W.cleared, W.asset_searches), ((500, 2000), None, None, 0))
        W.menu_open = True
        self.page("enabled", 1)
        W.run(1.4)
        self.assertEqual((self.d(self.MOB), self.d(self.LOOK)), ((200, 800), (80, 320)))
        self.assertIsNotNone(W.listener)

    def test_no_key(self):
        for key in ("none", "None", ""):
            self.assertEqual(len(list(self.start("range_key=" + key).binds)), 0)


class Page(unittest.TestCase):
    """page/reFramework.json, the page in reLink, within the limits of its 2.1.3 source."""

    def test_page(self):
        page = json.loads((ROOT / "page" / "reFramework.json").read_text(encoding="utf-8"))
        rt, logic = lua()
        text = rt.eval('(require("default_ini"))')
        live = set(logic.LIVE.values())
        for key, limit in (("name", 28), ("description", 128), ("version", 24), ("author", 40)):
            self.assertTrue(0 < len(page[key]) <= limit, key)
        self.assertRegex(page["id"], r"^[A-Za-z0-9_-][A-Za-z0-9._-]{0,63}$")
        for s in page["settings"]:
            self.assertTrue(len(s["label"]) <= 32 and len(s["help"]) <= 128, s["id"])
            self.assertEqual(s.get("apply") == "live", s["id"] in live, s["id"])
            if "min" in s:
                self.assertEqual((s["max"] - s["min"]) % s["step"], 0)
                self.assertLessEqual((s["max"] - s["min"]) / s["step"], 1000)
        self.assertEqual(relink_reads(text), {s["id"]: s["default"] for s in page["settings"]})


class Spec(unittest.TestCase):
    def test_generator(self):
        with tempfile.TemporaryDirectory() as d:
            dist = pathlib.Path(d, "d.csv")
            pri = pathlib.Path(d, "p.csv")
            dist.write_text("Index,Name,Property,Value\n"
                            "0,TestPriorityData,TimeBeforeRepeat,\"2000\"\n0,TestPriorityData,RepeatRandomBias,\"4000\"\n"
                            "1,a_Repeat,TimeBeforeRepeat,\"8000\"\n1,a_Repeat,RepeatRandomBias,\"3000\"\n"
                            "2,b_NoRepeat,TimeBeforeRepeat,\"0\"\n2,b_NoRepeat,RepeatRandomBias,\"0\"\n", encoding="utf-8")
            row = "|".join(["LogVoiceOff", "LogOff", "Default", "Default", "Default", "Default"] + ["LogOff"] * 11 +
                           ["Default"] + ["LogOff"] * 13)
            pri.write_text("Index,Name,Property,Value\n"
                           f"17,AutoTalk_Log,BehavierList_Array,\"{row}\"\n"
                           f"18,AutoTalk_Log_PVQuit,BehavierList_Array,\"{row}\"\n", encoding="utf-8")
            out = pathlib.Path(d, "o.json")
            subprocess.run([sys.executable, "-I", str(ROOT / "tools" / "make_spec.py"), str(dist), str(pri), str(out),
                            "--repeat-scale", "10"], check=True, capture_output=True)
            text = "\n".join(l for l in out.read_text(encoding="utf-8").splitlines() if not l.startswith("//"))
            spec = json.loads(text)
            rows = spec["tables"][0]["rows"]
            self.assertEqual([r["name"] for r in rows], ["a_Repeat"])
            self.assertEqual(rows[0]["set"], {"TimeBeforeRepeat": "80000", "RepeatRandomBias": "30000"})
            duck = spec["tables"][1]["rows"][0]["set"]["BehavierList_Array"]
            self.assertEqual(duck[2:6], ["LogOff", "LogOff", "LogOff", "Default"])
            self.assertEqual(duck[17], "LogOff")
            self.assertEqual(duck[0], "LogVoiceOff")


if __name__ == "__main__":
    unittest.main(verbosity=1)
