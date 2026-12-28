# Changelog

## 1.2.1

- Sound Direction set to Centre: passers-by and crowd reactions fade with distance again. In 1.2.0 they were heard at full volume from any distance.

## 1.2.0 (2026-12-27)

- Settings page in reLink (Options, Mods, Natural Chatter): on or off, hear from the character or the camera, sound direction, passer-by range, crowd reactions, range key. Changes count at once, except the key.
- The settings are now in End\Mods\NaturalChatter\NaturalChatter.ini. Yours are carried over from settings.txt at the first start, and later updates keep them.
- Centre (no left and right) now also counts for people at your side.

## 1.1.0

Crowd reactions (the grunts and gasps of a passer-by you walk up to or bump into) now fade out 4 m from you instead of 10 m. `crowd_range_m` in settings.txt sets it: 0 = the game's range, -1 = never heard.

## 1.0.0

First release: passer-by range from your character (10 m by default), Ctrl+Shift+V to change it in game, and a ten times longer repeat wait for passer-by lines. The listener faces Cloud's way, so turning the camera changes nothing. Repeating callers (attraction, stall and shop callers, touts, rallies and crowds; 734 lines in ten areas) move onto the passer-by range.
