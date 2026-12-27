-- The settings file as it is in the download (End/Mods/NaturalChatter/NaturalChatter.ini; tools/make_release.py writes it
-- from here). The mod also writes it when it is missing. fresh = 1 marks one the mod hasn't seen: logic.first_ini.
return [[
; Natural Chatter settings (FINAL FANTASY VII REBIRTH).
; With reLink installed you can change most of them in the game: Options, Mods, Natural Chatter.
; The mod looks at this file when the game's menu is open and at every load, so a change here counts from then on.
; The settings below "At the start" count from the next start of the game.

[NaturalChatter]

; 1 = on, 0 = the game's own ranges and listener. (Lines still wait longer before they repeat: that part is the pak file.)
enabled = 1

; Where you hear from. Character = where your character stands, so a passer-by's loudness doesn't change as the camera
; turns; conversations, cutscenes and loads keep the game's own listener. Camera = the game's own listener, a few metres
; behind you, all the time (with the short range below, people right beside you then sound distant).
hear_from = Character

; Which way sounds pan: Cloud = left and right follow your character's body, and turning the camera changes nothing;
; Camera = they follow the screen; Centre = no left and right at all. Counts with hear_from = Character.
listener_facing = Cloud

; How far passers-by can be heard, in metres: 0 to 50, in steps of 0.5. Full volume within a fifth of this distance, an
; even fade to silence at it. 10 = full to 2 m, silent from 10 m. Try 7.5 for quieter towns, 12.5 or 15 for livelier
; ones. 0 = the game's own range (full to 5 m, silent from 25 m).
range_m = 10

; How far the crowd's grunts and gasps (someone reacting as you walk up to them or bump into them) can be heard, in whole
; metres. The game's own: full to 2 m, silent from 10 m (0 here). 4 = full to 0.8 m, silent from 4 m. -1 = never heard.
crowd_range_m = 4

; The ranges Ctrl+Shift+V steps through (0 = the game's range). It applies the next one at once and saves it above.
range_steps = 7.5 10 12.5 15 0

; Advanced: range_m in centimetres, full volume up to asset_inner_cm, then fading to silence over asset_falloff_cm
; more. -1 = from range_m.
asset_inner_cm = -1
asset_falloff_cm = -1

; ---- At the start ----

; The key pressed with Ctrl+Shift for the next range. none = no key.
range_key = V

; Optional: a second, per-voice curve (full within full_cm, silent at silent_cm, times mob_gain). It takes hold up to a
; few seconds into a line, so it is off.
own_curve = 0
full_cm = 300
silent_cm = 1500
floor = 0
mob_gain = 0.7

; Development only (leave 0): probe = 1 adds test keys, log = 1 writes natural-chatter-log.txt, cost = 1 logs the
; mod's own game-thread time every 30 s.
probe = 0
log = 0
cost = 0

; 1 = a new file. The mod then fills in the settings you had before the update and sets this to 0.
fresh = 1
]]
