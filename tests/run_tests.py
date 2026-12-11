"""Offline tests: logic.lua under lupa, and the data spec generator. Run: python -I tests/run_tests.py"""
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "ue4ss" / "NaturalChatter" / "Scripts"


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
        self.assertFalse(s.listener_on_player)

    def test_shipped_settings_parse(self):
        text = (ROOT / "ue4ss" / "NaturalChatter" / "settings.txt").read_text(encoding="utf-8")
        s = self.logic.parse_settings(text)
        self.assertTrue(s.enabled)
        self.assertFalse(s.probe)
        self.assertFalse(s.log)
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
        for name in ("main.lua", "logic.lua", "game_thread_gate.lua"):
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
        self.assertEqual(L.set_range_in_text("log = 0", 7.5), "log = 0\nrange_m = 7.5\n")
        self.assertEqual(L.range_notice(7.5), "Passer-by voices: heard up to 7.5 m")
        self.assertEqual(L.range_notice(10), "Passer-by voices: heard up to 10 m")
        self.assertEqual(L.range_notice(0), "Passer-by voices: the game's range")
        shipped = L.parse_settings((ROOT / "ue4ss" / "NaturalChatter" / "settings.txt").read_text(encoding="utf-8"))
        self.assertEqual((shipped.range_key, shipped.range_steps), ("V", "7.5 10 12.5 15 0"))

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
