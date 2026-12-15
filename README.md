# E Pluribus Tonum (Amp Align)

*Out of many, one tone.*

Blend guitar amp tones in phase. A REAPER script for guitarists who layer two amp sounds from one performance.

You record a guitar, duplicate the track and put a different amp sim, cab IR or re-amp chain on the copy. The copy
now comes out a little early or late, because of latency a plugin doesn't report or a cab IR with pre-delay, and
sometimes with its polarity flipped. Blended with the original, the guitars thin out, lose low end and comb-filter.
Amp Align measures that and fixes it, so you don't have to nudge milliseconds by ear.

Then **compare amps on the copy**. Each amp lives in its own container with its own pedals in front, so you can
mould every tone to taste first, then blend it with the master in phase. Amp Align lines up each amp's timing,
polarity and phase rotation, gives each a button to switch to it while playing, and Level match keeps the
comparison fair. See [Comparing amps on the copy](#comparing-amps-on-the-copy).

Formerly called Phase Align.

## Use

1. Dial in the tone on the copy.
2. Select the **master**: the original guitar track you want to keep as it is.
3. Run **Amp Align**. The window shows the master on the left. On the right is a menu of tracks to line up
   to it. The track directly under the master is always the first entry and is already chosen; tracks that play
   the same audio are marked "(same audio)". Nothing is measured yet.
4. Pick the track from the menu, or click **Align** for the one already shown. Amp Align measures it and
   fixes it. Pick further tracks to line up more copies to the same master.
5. When the window says **Done**, press play and listen.

**Use selected track** makes the track currently selected in REAPER the master.

The window shows what it did, for example:

> Track 10 "Gtr Amp 2" lined up to master Track 9 "Gtr": moved −0.73 ms (−35.0 samples) earlier, polarity flipped. Match 94 %.

| Button | What it does |
| --- | --- |
| **Hearing: corrected / original** | A/B: switches between the corrected and the original settings. Whatever you hear when you close the window is what stays. |
| **Re-align** | Measures again, for example after changing the tone. |
| **Reset** | Next to Align. A clean slate for the track in the menu: playback offset off, polarity normal, REAPER's Phase Rotator removed, saved result forgotten. Use it to start again after changing amp models, plugins or pedals. Works on any track, also one aligned by an older version. Undo brings it back. |
| **Undo** | Undoes Amp Align's last change (one step; Reset gives a clean slate). REAPER's own undo works too: each run is one undo point. |
| **Phase rotation** slider | Turns the phase of every frequency of the copy by the same angle, using REAPER's stock Phase Rotator (added to the end of the copy's FX chain on first use). The match % next to it updates live as you drag, and the curve underneath shows the match over the whole −180°…+180° range. |
| **Best** | Sets the rotation, plus a fine timing touch-up within 0.5 ms, that matches best. |

The live readout is calculated from the renders Amp Align already made, so dragging needs no new render.
The first time you ever use the slider, Amp Align renders once to check which way the Phase Rotator turns,
and remembers the answer.

## Comparing amps on the copy

Put several amps on the copy track and compare them, each lined up with the master:

1. In the copy's FX chain, put each amp, with its own pedals or cab if it has any, in its **own container**:
   select its plugins, right-click them and choose **Move FX to container**; or choose **Add container** and drag
   the plugins into it. Amp Align can also do it for you: right-click an amp button and add a pedal (see below).
   Plugins outside containers, such as pedals in front, stay on for every amp.
2. Open Amp Align from the master. The copy shows one button per amp, named after the plugins in the container
   (or the container's own name, if you renamed it). The lit one is playing.
3. Click **Align all amps**. Each amp is rendered and measured in turn: a few seconds each.
4. Press play. Click an amp, or press **1–9 / 0** with the window focused, to switch while it plays. Each amp's
   own timing, polarity and phase rotation are put in place as you switch.

Each amp shows its offset, polarity, match % and how loud it is compared with the **level reference**: the first
aligned amp at the top of the list (the first in the FX chain). **Level match** (green when on, red when off)
turns every other amp up or down to the reference's level, so the louder amp doesn't win the comparison. The
reference stays exactly as it is, so adding a louder amp later changes nothing; to pick another reference, move that
amp to the top of the FX chain. It uses REAPER's stock Volume Adjustment plugin, added at the end of the chain as
"Amp Align level match" (at most ±24 dB). The copy's fader still sets the blend with the master.

**Pedals in front of an amp:** right-click an amp button. REAPER's FX browser opens with the copy track selected;
double-click a pedal plugin. Amp Align puts it in that amp's container, right in front of the amp. If the amp is
a plain plugin, it is first wrapped in a container of its own, and its alignment and loudness reading move with it.
The container is named after the amp in REAPER's FX chain too, and the name follows the amp chosen inside Guitar
Rig; rename it yourself and your name is kept. If the double-click lands somewhere else, click **Add the selected
one** in Amp Align. Adding pedals the usual REAPER way works too. Either way, an amp whose container changed since
it was aligned shows "changed since aligned", with its own **Align** button: it measures only that amp, then goes
back to the amp you were listening to.

A **Guitar Rig** button also shows the amp loaded in its rack, for example "Guitar Rig 7 – Citrus", and follows
along when you change amps inside Guitar Rig. Rename a plugin or container in REAPER to put your own name on its
button.

**Amps…** chooses which containers count as amps. You can also choose single plugins outside containers.
**Align** measures only the amp that is on.

**Saved with the project.** Each aligned track keeps its result, including its settings from before it was first
aligned, in the project. When you open Amp Align from the same master later, even after reopening the project,
the earlier results are shown again and A/B still works. The live match readout and **Best** come back after
**Re-align**. The window also follows REAPER's undo and redo. Projects aligned with Phase Align keep their results.

## How it works

- **Rendering.** It renders a few seconds of both tracks with all their FX, faster than real time. By default
  that is the busiest 8 seconds of the copy; if a time selection is set, it uses that instead. It uses REAPER's
  own post-fader stem render, so REAPER's plugin latency compensation is included: it measures what you hear.
  The temporary stem tracks and files are deleted again. Selection, mutes, solos and the time selection are put
  back.
- **Measuring.** It cross-correlates the two renders, averaged over many short windows, and searches ±50 ms.
  This gives:
  - the offset, to a fraction of a sample;
  - the polarity, from the sign of the peak;
  - a match figure: how alike the two tones are once lined up.
- **Fixing.** It sets the copy's **track playback offset** (Routing window → *Track playback offset*) and its
  **polarity** button. Your items don't move. It then renders and measures once more to check the result.

The two tracks are only changed if they clearly line up somewhere within ±50 ms.

**A limit of any delay-based fix:** two different amps don't just delay the sound, they also shift its phase by
different amounts at different frequencies. Amp Align finds the single best delay and polarity, and the phase
rotation slider gets closer still. When the match figure is low, the window says so. Getting closer than that
needs frequency-dependent all-pass correction, which is what plugins with a "spectral" mode do.

## Install

Requires REAPER 6.20 or later (track playback offset) and ReaImGui 0.10 or later. Comparing amps in containers
needs REAPER 7.06 or later.

**With [ReaPack](https://reapack.com)** (later updates arrive with Extensions → ReaPack → Synchronize packages):

1. **Extensions → ReaPack → Import repositories…**, paste
   `https://github.com/teebs-12/amp-align/raw/main/index.xml` and click OK.
2. **Extensions → ReaPack → Browse packages**: install **ReaImGui** (if you don't have it yet) and
   **Amp Align**, then click Apply. Restart REAPER if ReaImGui was new.
3. Run **"Script: AmpAlign.lua"** from the action list (type `ampalign` in its filter). Give it a shortcut
   or a toolbar button if you like.

**By hand:** copy `AmpAlign.lua` and the `lib` folder to a folder in REAPER's `Scripts` folder (on macOS
`~/Library/Application Support/REAPER/Scripts/`, on Windows `%APPDATA%\REAPER\Scripts\`). On the Mac that runs
REAPER, `tools/install_local.sh` does this. Then **Actions → Show action list → New action… → Load ReaScript…**
and pick `AmpAlign.lua`.

**Had Phase Align?** It is the same script under its new name. In ReaPack, remove the old repository
(Extensions → ReaPack → Manage repositories → right-click "teebs-12 Phase Align" → Uninstall), then import the new
address above. If you gave Phase Align a shortcut or toolbar button, set it up again for Amp Align.

## Releasing (for the maintainer)

Raise `@version` (and `@changelog`) in the header of `AmpAlign.lua`, commit and push, then run
`python3 -I tools/make_index.py` and commit and push `index.xml`.

## Tests

`tests/run.sh` runs the offline tests (plain Lua 5.4, no REAPER needed):

- the measuring, on a synthetic, strummed guitar-like signal against delayed, inverted, filtered, rotated and
  noisy copies of itself;
- the offset sign convention, the saved records and the level match sums;
- the window itself, on a stand-in REAPER: amp buttons and their names, switching, keys, Level match, A/B,
  Align all amps, the per-amp Align, pedals added by right-click, and container names.

## Licence

MIT, see `LICENSE`.
