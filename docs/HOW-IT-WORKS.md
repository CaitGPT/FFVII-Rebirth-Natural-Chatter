# How Natural Chatter works

Facts are tagged **[data]** (read from the game's tables), **[game]** (seen in the game, with the turn it was seen)
or **[guess]**. Our table census and the game evidence (logs, recordings) are kept outside this repo, because they
quote game text. "Turn" is one of our test sessions in the running game.

## How we measured

OBS's audio capture read silence during these tests, so every level comes from the game's own Windows audio session:
a Core Audio peak meter (`SessionPeak.ps1`, 20 samples a second) with music, sound effects and songs at 0 so only
voices play. One "cycle" teleports Cloud away (allowed only to place a mod test), routes back to a fixed spot, and
meters for 30 to 40 s. Spots: Kalm, Ned's Queen's Blood deck and the square beside it (library saves `b5c4a927e199`,
`0bace96ada7d`); Costa del Sol in front of Dokaccha (`c08680a1092b`). The mod's log (`log = 1`) names each voice as it
starts, with its distance from Cloud and from the camera.

## What the game does

- Passer-by lines are 3D voices on SQEX SEAD audio components. Their assets sit under `Voice/<lang>/Field/.../NPC_`,
  Queen's Blood call-outs under `Resident/CardGame/`, Costa del Sol barkers under `MeetupQuest/`. Main-cast field
  lines are under `PV_`, cutscenes under `Cut/`. [data, game turn 1]
- These passer-by kinds use one attenuation asset, `Resident/Voice_Talk_Mob_Attenuation`: full volume to 5 m,
  silent at 25 m. Writing its distances at runtime takes effect from the next line's first syllable. [game turn 1]
- Crowd reactions are separate: the grunts and gasps of a passer-by Cloud walks up to or bumps into
  (`Character/Mob/VO_{MB,MG,MM,MW,MX,MY}0000_00_*_Standard_voice_01..08`, 48 banks a language, each with a `look` and a
  `hit` cue). They play on the voice volume, and every bank carries its own attenuation,
  `Character/Voice_Mob_Look_Attenuation`: full volume to 2 m, silent at 10 m. Nothing else we sampled uses it (mob
  footsteps and cloth use `Common_Mob_Attenuation`). Game code plays the cue when the passer-by turns to look or is
  bumped, with no cooldown: one woman grunted twice in 2 s. An earlier version of this file put them on the passer-by
  asset; turn 1 ran with sound effects at 0, which silences them, so it could not tell. [data, game 2026-12-11]
- The listener is the camera. SEAD reads the whole UE listener transform: moving the listener 1 km up silenced every
  voice. `SetAudioListenerAttenuationOverride`, which moves only the distance point, does nothing for SEAD. [game turn 1]
- A passer-by starts its line when Cloud enters its response area (mostly 4 m). Repeats are governed by the line's
  `EventPriorityDistance` row: `TimeBeforeRepeat` (most lines 8 s, plus up to 3 s at random) and `RepeatDist`. 2,416
  actions share one row, `priDistTown_eclTypeFreeTalkLogRepeat`. [data]
- When a line plays the first time after a load varies a lot. The Kalm father-and-son line played 15 s after one
  load, and 2.5 to 6 minutes after others, with no package installed. Each approach before then got a crowd reaction
  from the same boy instead. [game turn 3]

## What the mod does

### 1. Listener on Cloud (Lua; on by default since turn 8, see Smoothness)

Once a second on the game thread (and after each load): if there is a party pawn, the camera's view target is that pawn or the field's
`CameraActor`, and the pawn is not in a cutscene (`AnimInstance.bPlayingCutScene`), the mod calls
`SetAudioListenerOverride(Cloud's root, no offset, rotation)`. UE adds the override rotation to the component's, so a
zero rotation faces Cloud's way. Otherwise it calls `ClearAudioListenerOverride` and the game's listener is back.

`listener_facing` picks the rotation:
- `cloud` (default since turn 9): zero, so left and right follow Cloud's body and turning the camera changes nothing.
- `camera`: the camera's yaw minus Cloud's, so left and right follow the screen. Every 200 ms the mod re-reads the two
  yaws and calls again when the result moved 2 degrees or more (see Cost).
- `centre`: roll 90, so the listener's right-hand side points up. That alone centres only someone in front of Cloud
  (turn 9 measured nothing else). In Remake, where the mod does the same, a speaker at the side still panned [game,
  Remake]; so since 1.2.0 `centre` also turns `bSpatialize` off on the passer-by and crowd assets. [game, turn 11,
  2026-12-26] A replayed line from 5 m away, Cloud turned to four sides: 0.0 dB between left and right each time (`Cloud`:
  about 40 dB when he stands side-on), and -12.8 dBFS each time with the camera 2.3 to 8 m from the speaker.
  With `bSpatialize` off the game also skips the fade (see Centre's own fade), so since 1.2.1 the mod fades these voices itself.

Turn 9, Costa del Sol, Cloud still 4.8 m from Dokaccha and facing him, the camera turned to 0, 90, 180 and 270 degrees
from Cloud's yaw, his line replayed at each, peak left / right in dBFS [game turn 9]:

| Facing | 0 | 90 | 180 | 270 |
|---|---|---|---|---|
| camera | -16.9 / -16.7 | -13.0 / -50.9 | -19.8 / -20.0 | -51.7 / -13.2 |
| cloud | -16.3 / -16.7 | -16.3 / -16.7 | -16.3 / -16.7 | -16.5 / -16.9 |
| centre | -16.6 / -17.5 | same | same | same |

The game's voices pan hard: side-on, the far ear is about 36 dB down and the near ear up about 3 dB, which a player
hears as the volume changing when the camera turns. With the game's own listener the camera's distance to the speaker
also swung from 2.3 to 7.7 m as it turned [game turn 9].

In the field the view target is a `CameraActor`, not the pawn; the first build waited for the pawn and never engaged
[game turn 2]. During a conversation with Ned the party pawn is gone, so the listener stays on the camera from the
start of the talk to the end of the challenge prompt, and returns to Cloud as the field comes back [game turn 3].
In cutscenes the party pawn is gone as well: entering Priscilla's rescue in Under Junon the mod gave the listener
back to the game as each scene began and took it back on Cloud 9 to 33 s after the field returned, and the scene
sounded normal [game, 2026-12-10, owner listening].

### 2. Shorter range (Lua)

After each load the mod sets the attenuation asset's inner radius and fall-off from `range_m` (default 10: full volume
to 2 m, silent from 10 m). The game's voice system fades passer-by voices in
a straight line between the two distances whatever curve the asset names: a "natural sound" curve gave the same
levels as linear. Story lines spoken in the field (Priscilla's call for help in Under Junon) use
`Common_Voice_Talk_Attenuation`, which the mod leaves alone. Advanced: `asset_inner_cm` and `asset_falloff_cm`.

Ctrl+Shift+V (`range_key`, `range_steps`) moves `range_m` to the next step, writes it into
`NaturalChatter.ini`, sets the asset again (all on the game thread) and calls the game's own
`EndMenuAPI.AddMessageLog_AnyThread` (no icon, default colour) to show the new range in the right-side message log.
Writing to the `EndMessageLogs` widget directly (`AddMessage`) added nothing visible: the game opens that panel itself.

A file check from the game loop can stall a frame on this PC (a small read or stat sometimes takes 10-70 ms), so the
mod does not watch the settings file while you play (see Settings).

### 3. Fewer repeats (data package)

`tools/make_spec.py` multiplies `TimeBeforeRepeat` and `RepeatRandomBias` by 10 on the 74 repeating
`EventPriorityDistance` rows (`TestPriorityData` excluded), or sets them to 600,000,000 ms for "once per area load".
`tools/Build-NaturalChatter.ps1` applies the spec with DataBuilder and packs it with UnrealReZen.

The same package moves three Costa del Sol attraction callers onto the passer-by range: the Run Wild attendant, the
Wheelie attendant and the Costa del Amor tour guide. Their lines are ordinary `Field/2110-COSTT` PlannerEvent rows
(`PV_COSTA_02_2200`, `_2405`, `PV_COSTA_03_0200`, `_0010` and `_0020`) but played with
`Character/Common_Voice_Talk_Attenuation`, the main cast's asset, so the shorter range missed them [game turn 9]. Each
row's `AttenuationOverride` goes from 0 to 5. In the exe's selector, 1 is the common asset, 2 to 4 and 6 to 7 the
`common_pv_talk_*` assets, and 5 `Resident/Voice_Talk_Mob_Attenuation` [data: disassembly; the developers' Gongaga voice
tests are named in the same order]. After the change both callers' lines logged the mob asset; Dokaccha's still did
[game turn 9]. The Run Wild attendant's line reused in her Talk conversation is another row and keeps the game's range.

An offline census then read every area's PlannerEvent, Action and State tables for other callers whose lines repeat
(`data/barkers.json`, 734 rows in 12 tables). A row counts when its action loops back to the state that starts it, has
a `FreeTalkLogRepeat` decline row, repeats on a timer, or is re-armed by its response area, and carries no story flag.
Left out: one-off story lines and crowd lines with main-story line IDs, minigame commentary (Titov's tournament), the
Gold Saucer PA (no speaker in the world) and lines already on the mob asset. 109 rows were on override 0 (most on the
common asset), the other 625 on 3, 4, 6 or 7 (`common_pv_talk_*`, 20 to 55 m), all now 5. A Costa del Sol stall
caller (`TK_COSTT_0265`, override 6) logged `common_pv_talk_Attenuation_02_short` before and the mob asset after
[game, 2026-12-10]. Kalm, Under Junon and Cosmo Canyon loaded and played normally with their tables replaced; callers
in the other areas were not visited. The package replaces those twelve tables whole, so another mod that edits one of
them would clash with it.

- x10: in Kalm the father-and-son line played on the first approach, then not again for 3.5 minutes of approaches
  every 30 to 40 s (vanilla: every approach). In Costa del Sol each passer-by line came back after about 97 s.
  [game turn 3]
- once: over three walk-ups nothing repeated; reloading the area re-armed the lines. [game turn 2]
- Both loaded and played beside Junon Colosseum's package, Biome Randomizer, No Popups and the test rig's other
  mods. [game turns 2, 3]
- Left out of the release: the `-duck` variants also set the `AutoTalk_Log` priority rows from `Default` to `LogOff`
  against subtitled main-cast talk (LiveEvent, PlanEvent_Subtitle, PlanLive_Subtitle). In the game's
  `EventPriorityChange`, `LogOff` hides the passer-by's subtitle and probably lowers its voice to
  `Talk_LogOff_Vol_Rate` (0.1) while the party talks. They load, but we found no saved spot where party banter and
  passers-by overlap, so their effect is unmeasured. [data; effect a guess]

### 4. Crowd reactions (Lua, 1.1.0)

With the chatter quieter, what was left of a walk through town was a string of grunts: a passer-by turning to look at
Cloud, or being bumped. Each crowd reaction bank carries `Character/Voice_Mob_Look_Attenuation` (full to 2 m, silent
from 10 m) on the sound itself. The mod writes that asset's distances like the passer-by asset, from `crowd_range_m`
(default 4: full to 0.8 m, silent from 4 m; 0 = the game's, -1 = silent). The asset isn't resident, so the mod never
keeps the object: every 5 s it looks it up by path and writes it again when it is a new copy.

Game check (2026-12-11, Epic, Costa del Sol, save `c08680a1092b`): jogging from the beach road to Dokaccha with voices
at 10, sound effects, music and songs at 0, so the only sounds are voices. The log names every reaction and the
attenuation on its sound (`Voice_Mob_Look_Attenuation`, the same object the mod wrote, its distances as written when
the grunt started). A probe key (Ctrl+Shift+K, `probe = 1`) switched between the setting, the game's values and
silent. Counting only reactions with no passer-by line within 4 s (the log notices a line up to a few seconds late).
Distances are from the log, which notices a sound up to a second late while Cloud jogs at about 5 m/s, so they are
approximate:

| Crowd range | Reactions | Heard | Peak |
| --- | --- | --- | --- |
| The game's (10 m) | 12, at 1.1 to 6.4 m | 11 | -13 to -23 dBFS |
| Silent | 8, at 3.6 to 6.5 m | 0 (one at -47 dBFS) | - |
| 4 m (probe run) | 2, at 4.5 and 4.7 m | 0 | - |
| 4 m (shipped settings, own run) | 4, at 1.8 to 6.5 m | 2 (1.8 and 3.3 m) | -14 to -15; -43 at 4 m; silent at 6.5 m |

Whether the sound plays on the voice or the sound-effects volume: voices. With voices at 0 and sound effects at 5 no
reaction stood out. Not checked: reactions within 4 m at the 4 m setting on their own (every one we caught overlapped a
passer-by line), and the `hit` cue (bumps) apart from `look`; both use the same asset. Playing a reaction again from
Lua (`SpawnSoundAtLocation`, by index or by the cue name `look`) made no sound, so the check used reactions as they
happened.

### 5. Settings (1.2.0)

`End/Mods/NaturalChatter` holds the settings file and `reFramework.json`, the page in
[reLink](https://github.com/SkylerWallace/reLink). What shaped it:

- **reLink writes the file, the mod reads it.** The mod reads `NaturalChatter.ini` once a second while
  `EndMenuAPI.IsPauseMenuClosed()` is false (Options is inside that menu), once when it closes, and after a load, which
  covers Options at the title screen. Never while you just play. All of the page's rows but the key are live.
- **The file has to be in the download.** reLink 2.1.0 closed the game at the start when a page's file was missing. So an
  update puts a new file over the player's. The mod therefore keeps a copy (`settings-copy.ini` in its own folder),
  written when it sees a change. `fresh = 1` marks a new file: at the start the mod fills it in from the copy, or from the
  `settings.txt` of 1.1.0 and earlier, and sets it to 0. A value changed by hand in the new file wins.
- **One value that isn't on the page takes the whole page away**, down to the capital letter (`cloud` for `Cloud`). So
  `range_m` moves in steps of 0.5 and `crowd_range_m` in whole metres, and at the start the mod rewrites anything else in
  the file as the page has it.

[game, turn 11, reLink 2.1.0, Epic] Every live row counted within a second or so with Options still open, at the title screen
too. An update over 1.1.0 and a second one over 1.2.0 kept the player's values. After a conversation the listener was back
on Cloud when the field returned.

### 6. Lines without a fade: none found

In Remake some background lines are started without a distance rule and carry for up to 2 km, so we looked for the same
here (2026-12-26). [data] Every free-talk line of a passer-by names a rule, bar one action in the Gold Saucer that has a
25 m range of its own; none of the kind Remake has. [game] Of the 93 different passer-by lines in all our logs, every one played with such an asset, except the Run
Wild and Wheelie attendants, which 1.0.0 had already moved. What is left: about 190 passer-by lines have a talk range of
their own of 20 to 55 m (overrides 3, 4, 6 and 7; most on the cargo ship and in the Gold Saucer) and don't follow
`range_m`. They do fade.

## Dead ends

- **An "Overhear" prompt** (the issue's first idea: silence chatter, play a line on a button press). We
  dropped the prompt; the research is in the census.
- **A per-voice volume curve** (`own_curve`, off by default). `SetVolumeMultiplier` works on SEAD voices, but a line
  already playing when the mod first sees it keeps full volume for up to 4 s, and the new-object notice missed 128 of
  438 audio components on one load. [game turn 1]
- **Holding back repeats in Lua** instead of the data package. Turn 2 made it look as if the data cooldown blocked the
  Kalm pair's first play, so we tried muting repeats per voice. Each held-back line still leaked 0.2 to 0.5 s, the
  game sets a line on its component and starts it in the same moment so nothing can mute it earlier, and catching
  missed components needed a 200 ms scan after each load. Turn 3 showed the data package never blocked the pair: the
  game's own first play is just slow. Removed.
- **Turning the camera from Lua** to test panning: `SetControlRotation` does not move this game's camera.

## Balance against the main cast

Peak level of each line, voices only (music, sound effects and songs at 0, voices at 10), from the game's own audio
session. [game turns 1, 3, 4, 6]

| Voices | Distance from Cloud | Peak per line |
|---|---|---|
| Party banter, Mythril Mine (11 lines) | 0.7 to 14 m | -10.7 to -14.1 dBFS, median -11.6 |
| Passers-by and Ned, Kalm, no mod | 5 to 14 m | -8.1 to -13.0 dBFS; 10 to 14 m: -8.1 to -10.5 |
| Passers-by, Kalm and Costa del Sol, with the mod | 1.7 to 5.6 m | -11.0 to -15.9 dBFS |
| Same, with the mod | 12 to 18 m | -15.1 to -30.5 dBFS |
| Party banter, Mythril Mine (11 lines), turn 6 default | camera 2 to 18 m | -10.1 to -12.9 dBFS, median -11.5 |
| Ned (Kalm) and Dokaccha (Costa del Sol), turn 6 default | camera 6 to 10 m | -14.5 to -16.7 dBFS |
| Passers-by, Costa del Sol, turn 6 default | camera 8.5 m; 14.6 m | -16.4; -28.5 dBFS |

The first two "with the mod" rows had the listener on Cloud, as the current default does. The turn 6 default rows
(listener on the camera, shorter range, game turn 6; distances from the camera) put the loudest passer-by 1.6 dB
under the quietest party line and about 4 dB under the party's median. Crowd reactions
(`VO_M*0000_00_*_Standard_voice_*`, section 4) are left out. Party banter barely changes with distance. Without the mod a passer-by 10 m away was louder than the party; with it
a passer-by at arm's length is about level with the party, and one across the square is well below it. The same
Kalm lines (`KALMT_NPC_10_0200_8200..8300`) peaked at -8 to -10.5 dBFS from 10 to 11 m without the mod and -14 to
-15 dBFS from 3 to 4 m with it.

Left and right: the meter reads music equally in both channels (-17.5 and -18 dBFS), and the session's channel
volumes are equal. Voices lean left at the Kalm deck and slightly right in Costa del Sol, so they pan by where the
speaker stands. [game turn 4]

## Cost

Measured with `perf_window.py` at the Kalm deck (`b5c4a927e199`), 60 s standing and 75 s of walk-ups, and with the
mod's own counter (`cost = 1` logs its game-thread time every 30 s). [game turn 4]

| Build | Game thread | Longest update | fps standing / walking |
|---|---|---|---|
| No mod | - | - | 30.0 / 27.0 |
| 10 updates a second, full check each | 4.4 to 4.7 ms/s | 5 ms | 29.4 / 25.2 |
| 10 a second, full check twice a second | 2.7 to 3.6 ms/s | 5 ms | 29.0 / 25.1 |
| **5 a second, full check once a second (current)** | **1.1 to 2.0 ms/s** | **3 ms** | **29.9 / 25.8** |

The two rotation reads (`GetCameraRotation`, `K2_GetComponentRotation`) cost about 0.3 ms per update, so the rate
sets the cost. Between full checks an update only turns the listener with the camera; the full check (party pawn,
view target, cutscene flag, attenuation asset) runs once a second and after each load. So the listener can lag a
camera turn by up to 0.2 s, and the hand-back to the camera can take up to 1 s. No whole-game searches; voices are only
followed one by one when `own_curve`, `probe` or `log` is on. The walking windows with the mod showed 6 to 14 frames
a minute over 50 ms and the one without it none; the mod's own longest update was 3 to 5 ms, so those frames are not
its updates, but we have not found their cause.

## Centre's own fade (1.2.1)

With `bSpatialize` off, the game's audio engine takes no notice of the distance. Version 1.2.0 with Centre, range 10: the same
line at 1.9, 5, 8, 12, 20 and 40 m, 0 dB each time (+0.4 at most), and the crowd's asset the same. [game, turn 12, 2026-12-28, Costa del Sol,
Epic] Remake keeps the cut at the end of the range; Rebirth doesn't. These don't bring the fade back: `bEnableSQEXSEADVolumeAttenuate`,
`OmniRadius`. The listener's tilt alone, with `bSpatialize` on, fades, but only people on Cloud's own level stay in the middle: 1.5 m
higher and 5 m to the side is 40 dB to one side.

So with Centre the mod sets the volume of each voice (`fade_lines`):
- Ten times a second it looks at the people within the longest range plus 2 m (`SphereOverlapActors`), and once a second within 30 m.
- A passer-by's line is an audio component on the speaker's capsule, a grunt one on the mesh, behind the clothes. Other sounds on
  people are named `AS_`, `FS_` or `SE_` and are left alone. A crowd sound carries its attenuation asset itself.
- `AdjustVolume(0, level, 0)` sets the level at once. Over a time shorter than one long frame the level overshoots below 0, and that
  ends the line. All three arguments are needed.
- The game goes on with a conversation after Cloud has walked away: the next lines began at 12 and 24 m. So the places where lines
  were spoken in the last 20 s are looked at as well, wherever Cloud is.

Measured with the final build on people in Costa del Sol, against the same line at full level [game, turn 12]:

| Speaker | 3.2 m | 5.6 m | 6.9 m | 9.6 m | 14 m |
|---|---|---|---|---|---|
| Passer-by, range 10 | -1.4 | -5.2 | -8.3 | -26.1 | silent |
| By the formula | -1.4 | -5.2 | -8.3 | -26.1 | silent |

Crowd, range 4: 2.3 m -6.3 (formula -5.6), 3.0 m -13.1 (-10.2), 5.6 m silent; the people sway by some 15 cm, and against the
distance the mod read at that moment (2.48 and 3.14 m) both are within 2 dB. Left and right were equal everywhere. Range 0 with Centre: 5.6 m -0.3
and 14 m -5.2, as the game's own range should be. Lines and grunts that people spoke by themselves faded too, one of them step by step
from 6.7 to 10 m as Cloud walked off. Switching between Cloud and Centre in the menu worked both ways.

What is left: a voice is at full volume until it is found, so for up to 0.1 s, and for up to a second if someone who hasn't spoken
before starts more than 12 m away. A line that was already playing when Centre is chosen keeps the game's fade.

Cost, on a PC slowed by other work: 28 to 34 ms of game-thread time a second among 15 people within 12 m and 42 within 30 m, against
2 ms with Cloud or Camera, which do none of this. That is over our 10 ms budget; we have not measured it on an idle PC or in a quiet
place. Earlier builds cost 44 to 105 ms: they looked up to 40 times a second, and checked all of a person's clothes.

## Smoothness while walking (turn 5)

Turn 4's walk windows showed 6 to 14 frames a minute over 50 ms with the mod and none without it. Turn 5 split it.
Each row is one run; "route fps" and "over 50 ms" count only the seconds spent walking (`turn5\walk2.py`: teleport to
the start, route about 75 m to Dokaccha, ten times; `turn5\walk.py`: a route-only loop in the Kalm plaza).

| Place | Build | Route fps | Frames over 50 ms a minute |
|---|---|---|---|
| Kalm loop | no mod | 27.2 | 1.0 |
| Kalm loop | Lua + x10 package (listener on Cloud) | 24.9 | 3.3 |
| Kalm loop | Lua alone (listener on Cloud) | 24.2 | 3.3 |
| Costa del Sol | no mod | 24.6 | 11.4 |
| Costa del Sol | Lua, listener on Cloud, never re-turned | 22.5 | 15.3 |
| Costa del Sol | Lua, listener off | 27.9 | 4.5 |
| Costa del Sol | Lua, the same override attached to the camera | 27.5 | 4.5 |

- The data package is not the cause: the Lua alone does the same.
- The calls are not the cause: the listener override attached to the camera, with the same rotation reads and
  updates, matches the listener-off run, and a listener on Cloud that is never re-turned is still slow.
- So the cost comes with where the listener stands. With it at Cloud the game does more work each frame while
  walking: GPU busy fell from 98.6 % to 88.7-91.6 % in the Kalm loop and was lowest (73.8 %) in the
  listener-on-Cloud run in Costa del Sol (vanilla 78.0 %, listener off 86.2 %, camera 88.0 %), so the CPU holds frames
  back. We have not found what
  that work is [guess: sounds near Cloud that the camera's distance had culled, or the game's own use of the listener
  position].
- Same-build runs vary by a few fps (the vanilla runs in Kalm and Costa del Sol differ from the listener-off runs by
  more than the mod could explain), so the listener-off rows read as "no worse than vanilla", not better. Every
  listener-on-Cloud run, in both towns and in turn 4, was slower than every run without it at the same place.

Turn 6 default: `listener_on_player = 0`. The shorter range and the cooldown package stay on; they cost
nothing measurable. A cheaper way to measure distance from Cloud (a listener between the camera and Cloud, or at
Cloud's position but camera height) is untested.

Turn 8 retest, one game session, alternating blocks of five walks: listener on Cloud 28.0 fps (median), at head
height 27.6, on the camera 27.5, so no measurable cost. The turn 5 runs were in separate launches with other mods
installed; that setup has not been re-run. Since turn 8 the default is `listener_on_player = 1`.

Harness note: from about 03:30Z the route walker's last step in the Kalm plaza failed with
`topology_not_captured_here` in every launch, with or without the mod; Costa del Sol routes were fine.
