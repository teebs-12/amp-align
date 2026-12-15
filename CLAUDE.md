# Phase Align: notes for working on this repo

A REAPER ReaScript (Lua 5.4, ReaImGui 0.10 window). It aligns a copy of a track to a **master** track:
- timing, with the copy's track playback offset;
- polarity, with the copy's polarity button;
- optionally phase rotation, with REAPER's stock JS Phase Rotator.

## Layout
| Path | What it does |
| --- | --- |
| `PhaseAlign.lua` | Entry point and the ImGui window. Its header (`@version`, `@changelog`, `@about`, `@provides`) feeds ReaPack. |
| `lib/fft.lua`, `lib/xcorr.lua` | Pure Lua, unit-tested: FFT, averaged cross-correlation (lag, polarity, match, confidence) and the analytic correlation used to predict the match at any phase rotation. |
| `lib/align.lua` | Pure Lua, unit-tested: offset maths and sign convention, verdicts, wording, the `A.plan`/`A.score` helpers. |
| `lib/session.lua` | Everything that calls REAPER. |
| `tests/run.sh` | Offline tests. Uses `lua5.4` from PATH, or `~/.local/bin/lua5.4` (built from lua.org source; macOS has no Lua). |
| `tools/install_local.sh` | Copies the script into this Mac's `REAPER/Scripts/PhaseAlign`. |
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
- Each aligned copy track keeps a record in `P_EXT:PhaseAlign_record` (key=value lines, `A.encode_record` /
  `A.decode_record`; `master=` is the master's track GUID). It is written inside the same undo block as the change it
  describes, so REAPER's undo / redo puts the matching record back. The window fingerprints all records
  (`S.records_sig`) twice a second and reloads its rows when they change; measuring data (`r.an` etc.) lives only in
  memory and is carried over when the record's `run=` id is unchanged.
- Sign convention: a positive lag means the copy is late, so new offset = old offset − lag / srate.

## Checks before handing over a change
1. `tests/run.sh` must pass.
2. Check that every `reaper.*` and `ImGui.*` name exists:
   - REAPER: in `strings` of `/Applications/REAPER.app/Contents/MacOS/REAPER`;
   - ImGui: in `Scripts/ReaTeam Extensions/API/ReaImGui_Demo.lua`.
3. `tools/install_local.sh`, then the user closes and reopens the window. The running window keeps the old code.
4. The script is registered in the user's action list as "Custom: PhaseAlign.lua".

## Release (only when the user asks to publish)
1. Raise `@version` and `@changelog` in `PhaseAlign.lua`, commit, and push to `teebs-12/phase-align` (branch `main`).
2. Run `python3 -I tools/make_index.py`, then commit and push `index.xml`.
3. ReaPack URL: `https://github.com/teebs-12/phase-align/raw/main/index.xml`.
