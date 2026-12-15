# Amp Align (formerly Phase Align): notes for working on this repo

A REAPER ReaScript (Lua 5.4, ReaImGui 0.10 window). It aligns a copy of a track to a **master** track:
- timing, with the copy's track playback offset;
- polarity, with the copy's polarity button;
- optionally phase rotation, with REAPER's stock JS Phase Rotator.

It is a guitar script: blending two amp tones from one performance, and comparing amps on the copy.

**Renamed in 0.8.0 (16 Dec 2026):** Phase Align → Amp Align (`AmpAlign.lua`, repo `teebs-12/amp-align`). This folder
stays `~/Claude/phase-align` (the user's decision: conversation history is filed under it). The internal names
saved in projects and settings keep `PhaseAlign` (`P_EXT:PhaseAlign_*`, ExtState section `PhaseAlign`): never
rename them, or projects aligned earlier lose their results.

## Layout
| Path | What it does |
| --- | --- |
| `AmpAlign.lua` | Entry point and the ImGui window. Its header (`@version`, `@changelog`, `@about`, `@provides`) feeds ReaPack. |
| `lib/fft.lua`, `lib/xcorr.lua` | Pure Lua, unit-tested: FFT, averaged cross-correlation (lag, polarity, match, confidence) and the analytic correlation used to predict the match at any phase rotation. |
| `lib/align.lua` | Pure Lua, unit-tested: offset maths and sign convention, verdicts, wording, the `A.plan`/`A.score` helpers. |
| `lib/session.lua` | Everything that calls REAPER. |
| `tests/unit_window_*.lua` | The window and the amp features run on a stand-in REAPER and ImGui (no REAPER needed). |
| `tests/run.sh` | Offline tests. Uses `lua5.4` from PATH, or `~/.local/bin/lua5.4` (built from lua.org source; macOS has no Lua). |
| `tools/install_local.sh` | Copies the script into this Mac's `REAPER/Scripts/AmpAlign`. |
| `tools/make_index.py` | Writes the ReaPack `index.xml`. |

## How the user works (keep it this way)
- They launch from the **master** track. It is shown on the left and is never changed.
- On the right is a menu of tracks to line up. The track directly **under** the master is always the first entry and is preselected.
- **Nothing is measured on launch.** Measuring starts only when a track is picked from the menu or Align is clicked.
- They want the fix applied first, then to listen. There is no live analyzer.

## REAPER facts this relies on
- Measuring renders each track with "Track: Render selected area of tracks to stereo post-fader stem tracks (and mute originals)". The command ID is found by name at runtime (`kbd_getTextFromCmd`) and cached in ExtState `PhaseAlign/stem_cmd`.
- The temporary stem tracks and files are deleted afterwards, but never a file another item still uses.
- Selection, mutes, solos, the time selection, the cursor and the view are restored after rendering.
- Phase Rotator direction is checked once with a render and stored in ExtState `PhaseAlign/rot_sign` (+1 or −1).
- Each aligned copy track keeps a record in `P_EXT:PhaseAlign_record` (v=2: shared `master=`, `orig=`, `rot_added=`,
  `rot_start=`, then one `amp=<container FX GUID>` block per amp, `amp=` empty = whole track; `A.encode_track` /
  `A.decode_track` / `A.track_put` / `A.track_rows`, and v=1 records from 0.5/0.6 still read). It is written inside the
  same undo block as the change, so REAPER's undo / redo puts the matching record back. The window reloads all rows
  from the records after each of its own changes and when `S.records_sig` changes; measuring data (`r.an` etc.) lives
  only in memory and is carried over when the amp's `run=` id is unchanged.
- Amps: top-level containers on the copy are amp choices; `P_EXT:PhaseAlign_amps` holds exceptions (`+{guid}`: a
  plugin chosen, `-{guid}`: a container left out). Switching = enable one, bypass the others, `S.hear` the amp's row.
  Level match = stock `JS:utility/volume` renamed "Amp Align level match" (0.7.x: "Phase Align level match", still recognised and renamed when set) (its Max Volume set to 150 so it doesn't
  clip at 0 dB); an amp's level is measured with it off and with the copy's fader divided out (`level=` in the record,
  dB vs the master). Level match matches each amp to the **reference amp**: the first amp in the amp list (FX
  chain order, `S.amp_order`) that has a reading (`A.level_gains`; up or down, at most ±24 dB). The user's choice:
  not the master (that turned loud amps down), not the loudest (a new louder amp would shift everything).
  `S.records_sig` includes the amp order, so moving an amp in the chain re-reads the rows.
- Button names: renamed name if renamed in REAPER; else the plugin name without type prefix and vendor; for Guitar
  Rig plus the amp in its rack (`S.rack_amps`: from its parameter names, a component "<X> On/Off" that is on and has
  "<X> Bass" and "<X> Treble"; your track 10 rack reads "Citrus" + "Matched Cabinet Pro"; cached 2 s per plugin).
- Pedals: right-click an amp button → `start_pedal` (copy track selected only, FX browser opened via action 40271,
  checked by name) → `watch_pedal` sees a new top-level plugin → `S.add_pedal` wraps a plain amp in a new container
  (`TrackFX_AddByName(tr, "Container", false, -1000 - index)`, then `TrackFX_CopyToTrack` into container slot
  `0x2000000 + (pos+1)*(count+1) + (c+1)`), records `@{container}{amp}` in `PhaseAlign_amps`, moves the amp's
  results to the container GUID, and puts the pedal right before the amp. `S.name_containers` sets those containers'
  REAPER name (`renamed_name`) to the amp's name and keeps it current; `P_EXT:PhaseAlign_names` remembers the name it
  gave, so a container the user renamed is left alone. Checked in REAPER 7.61 on a temporary track
  (16 Dec 2026). `r.chain` (children GUIDs and on/off) is saved with each result for "changed since aligned".
- Every amp in a run starts from the track's "before Amp Align" settings (`prepare_amp`, `bases` in `S.run`).
- Sign convention: a positive lag means the copy is late, so new offset = old offset − lag / srate.

## Checks before handing over a change
1. `tests/run.sh` must pass.
2. Check that every `reaper.*` and `ImGui.*` name exists:
   - REAPER: in `strings` of `/Applications/REAPER.app/Contents/MacOS/REAPER`;
   - ImGui: in `Scripts/ReaTeam Extensions/API/ReaImGui_Demo.lua`, or as `-API_ImGui_<name>` in `strings` of
     `UserPlugins/reaper_imgui-arm64.dylib` (the demo doesn't use every name).
3. `tools/install_local.sh`, then the user closes and reopens the window. The running window keeps the old code.
4. The script is registered in the user's action list as "Custom: AmpAlign.lua".

## Release (only when the user asks to publish)
1. Raise `@version` and `@changelog` in `AmpAlign.lua`, commit, and push to `teebs-12/amp-align` (branch `main`).
2. Run `python3 -I tools/make_index.py`, then commit and push `index.xml`.
3. ReaPack URL: `https://github.com/teebs-12/amp-align/raw/main/index.xml`.
