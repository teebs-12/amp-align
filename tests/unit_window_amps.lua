-- The window with amps, on a stand-in REAPER: labels, switching by click and key, level match, A/B, Amps..., Reset.
-- Stand-in REAPER + ImGui: runs AmpAlign.lua's window code on a copy track with two amp containers.
local LIB = "./"
local function T(n, name, fx) return { guid = "{T" .. n .. "}", name = name, fx = fx or {}, ext = {},
  info = { D_PLAY_OFFSET = 0, I_PLAY_OFFSET_FLAG = 1, B_PHASE = 0, IP_TRACKNUMBER = n, D_VOL = 1 } } end
local function FX(name, opts) opts = opts or {}; return { name = name, guid = opts.guid or ("{" .. name .. "}"), on = opts.on ~= false,
  type = opts.type or "VST3", kids = opts.kids, renamed = opts.renamed or "", ident = opts.ident or name, p = { [0] = 0, [1] = 0 } } end
local master = T(1, "L squishy", { FX("VST3: Archetype Nolly X (Neural DSP)") })
local copy = T(2, "L squishy", {
  FX("VST: GTune (GVST)"),
  FX("Container", { type = "Container", guid = "{C1}", kids = { FX("VST3: Ampknob - Trivium Rhythm (Bogren Digital)"), FX("VST3: IR Loader (X)") } }),
  FX("Container", { type = "Container", guid = "{C2}", on = false, kids = { FX("VST3: Guitar Rig 7 (Native Instruments)") } }),
})
local tracks = { master, copy, T(3, "other") }
local selected = master
local undo = {}
local function fxat(t, i)
  if i >= 0x2000000 then local x = i - 0x2000000; return t._addr[x] end
  return t.fx[i + 1]
end
reaper = setmetatable({
  CountTracks = function() return #tracks end,
  GetTrack = function(_, i) return tracks[i + 1] end,
  GetSelectedTrack = function() return selected end,
  GetTrackGUID = function(t) return t.guid end,
  ValidatePtr = function(t) return t ~= nil end,
  GetTrackName = function(t) return true, t.name end,
  GetMediaTrackInfo_Value = function(t, k) return t.info[k] or 0 end,
  SetMediaTrackInfo_Value = function(t, k, v) t.info[k] = v end,
  GetSetMediaTrackInfo_String = function(t, k, v, set) if set then t.ext[k] = v end return true, t.ext[k] or "" end,
  TrackFX_GetCount = function(t) return #t.fx end,
  TrackFX_GetFXName = function(t, i) local f = fxat(t, i); return true, f.renamed ~= "" and f.renamed or f.name end,
  TrackFX_GetFXGUID = function(t, i) return fxat(t, i).guid end,
  TrackFX_GetEnabled = function(t, i) return fxat(t, i).on end,
  TrackFX_SetEnabled = function(t, i, on) fxat(t, i).on = on end,
  TrackFX_GetParam = function(t, i, p) return fxat(t, i).p[p] end,
  TrackFX_SetParam = function(t, i, p, v) fxat(t, i).p[p] = v end,
  TrackFX_Delete = function(t, i) table.remove(t.fx, i + 1) end,
  TrackFX_SetNamedConfigParm = function(t, i, k, v) if k == "renamed_name" then fxat(t, i).renamed = v end return true end,
  TrackFX_GetNamedConfigParm = function(t, i, k)
    local f = fxat(t, i)
    if k == "fx_type" then return true, f.type end
    if k == "renamed_name" then return true, f.renamed end
    if k == "fx_ident" then return true, f.ident end
    if k == "container_count" then return true, tostring(#(f.kids or {})) end
    local j = k:match("^container_item%.(%d+)$")
    if j then t._addr = t._addr or {}; local a = #t._addr + 1; t._addr[a] = f.kids[tonumber(j) + 1]; return true, tostring(0x2000000 + a) end
    return false, ""
  end,
  TrackFX_AddByName = function(t, name) local f = FX(name == "JS:utility/volume" and "JS: Volume Adjustment" or name,
    { type = "JS", ident = name }); f.p[0] = 6; t.fx[#t.fx + 1] = f; return #t.fx - 1 end,
  Undo_BeginBlock2 = function() end,
  Undo_EndBlock2 = function(_, n) undo[#undo + 1] = n end,
  Undo_CanUndo2 = function() return undo[#undo] end,
  Undo_OnStateChangeEx2 = function(_, n) undo[#undo + 1] = n end,
  GetExtState = function() return "" end, SetExtState = function() end,
  time_precise = function() return os.clock() * 1000 end,
  ImGui_GetBuiltinPath = function() return "/nonexistent" end,
  set_action_options = function() end, atexit = function() end,
  defer = function() end, ShowConsoleMsg = function(m) io.stderr:write(m) end, ShowMessageBox = function(m) print(m) end,
  TrackList_AdjustWindows = function() end, UpdateArrange = function() end, PreventUIRefresh = function() end,
  CountTrackMediaItems = function() return 0 end,
  TrackFX_GetNumParams = function(t, i) return #(fxat(t, i).params or {}) end,
  TrackFX_GetParamName = function(t, i, p) return true, fxat(t, i).params[p + 1][1] end,
  TrackFX_GetFormattedParamValue = function(t, i, p) return true, fxat(t, i).params[p + 1][2] end,
}, { __index = function(_, k) error("reaper." .. k .. " not stubbed", 2) end })

-- ImGui stub: buttons whose label contains CLICK are clicked; KEY is the key pressed.
CLICK, KEY = nil, nil
SHOWN = {}
local ImGui = setmetatable({}, { __index = function(t, k)
  if k:match("^[A-Z][%w]*_") then return k end -- constants
  return function(ctx, label, ...)
    if k == "Begin" then return true, true end
    if k == "Button" or k == "SmallButton" or k == "Selectable" then
      if type(label) == "string" then SHOWN[#SHOWN + 1] = label end
      return CLICK ~= nil and type(label) == "string" and label:find(CLICK, 1, true) ~= nil
    end
    if k == "BeginPopup" then return POPUP == true end
    if k == "IsKeyPressed" then return label == KEY end
    if k == "IsWindowFocused" then return true end
    if k == "SliderInt" then return false, select(1, ...) end
    if k == "Text" or k == "TextColored" then
      local s = k == "Text" and label or select(1, ...)
      SHOWN[#SHOWN + 1] = s
    end
    return false
  end
end })
package.preload["imgui"] = function() return function() return ImGui end end
package.path = LIB .. "lib/?.lua;" .. package.path

-- Saved results from an earlier session: amp C1 aligned (flipped, -0.07 ms, 6 dB louder than the master), amp C2
-- aligned (-0.1 ms, as loud as the master, so 6 dB quieter than C1).
local A = require("align")
local orig = { offset = 0, flag = 1, phase = 0 }
copy.ext["P_EXT:PhaseAlign_record"] = A.encode_track({ master = "{T1}", orig = orig, rot_added = false, amps = {
  { amp_id = "{C1}", amp_label = "Ampknob - Trivium Rhythm + IR Loader", run = "r1", status = "done", srate = 48000,
    change_s = -0.00007, match = 0.71, fixed = { offset = -0.00007, flag = 0, phase = 1 }, rot = 0, level_db = 6 },
  { amp_id = "{C2}", amp_label = "Guitar Rig 7", run = "r1", status = "done", srate = 48000,
    change_s = -0.0001, match = 0.64, fixed = { offset = -0.0001, flag = 0, phase = 0 }, rot = 0, level_db = 0 } } })
copy.info.D_PLAY_OFFSET, copy.info.I_PLAY_OFFSET_FLAG, copy.info.B_PHASE = -0.00007, 0, 1

local chunk = assert(loadfile(LIB .. "AmpAlign.lua"))
-- expose the window's locals through debug: run main chunk, then grab frame via upvalue of loop
local captured
reaper.defer = function(f) captured = captured or f end
chunk()
local function frame_once() SHOWN = {}; captured() end
local function shown(pat) for _, s in ipairs(SHOWN) do if tostring(s):find(pat, 1, true) then return true end end end

frame_once()
assert(shown("Ampknob - Trivium Rhythm + IR Loader"), "amp 1 labelled after its plugins")
assert(shown("Guitar Rig 7"), "amp 2 labelled")
assert(not shown("GTune"), "pedal outside containers is not an amp")
assert(shown("level reference") and shown("-6.0 dB"), "loudness compared with the reference (top) amp")
assert(shown("Level match: on###level"), "Level match button says on")
assert(shown("Align all amps"), "Align all amps offered")
print("ok: amps listed and labelled")

-- Click amp 2: it turns on, amp 1 off; its alignment, and Level match brings it up 6 dB to amp 1's level.
CLICK = "Guitar Rig 7"; frame_once(); CLICK = nil
assert(copy.fx[3].on and not copy.fx[2].on and copy.fx[1].on, "amp 2 on, amp 1 off, pedal stays on")
assert(copy.info.B_PHASE == 0 and math.abs(copy.info.D_PLAY_OFFSET + 0.0001) < 1e-12, "amp 2 alignment")
local g = copy.fx[#copy.fx]
assert(g.renamed == "Amp Align level match" and g.on and g.p[0] == 6 and g.p[1] == 150, "amp 2 up +6 dB, no ceiling")
print("ok: click switches amp, quieter amp brought up")

-- Key 1: back to amp 1 (the loudest): its alignment, and no level change.
KEY = ImGui.Key_1; frame_once(); KEY = nil
assert(copy.fx[2].on and not copy.fx[3].on, "key 1 -> amp 1")
assert(copy.info.B_PHASE == 1 and math.abs(copy.info.D_PLAY_OFFSET + 0.00007) < 1e-12, "amp 1 alignment back")
assert(not g.on, "loudest amp: level match adds nothing")
KEY = ImGui.Key_2; frame_once(); KEY = nil
assert(g.on and g.p[0] == 6, "key 2 -> amp 2 brought up again")
print("ok: keys switch amps")

-- A level match stage from before the rename ("Phase Align level match") is taken over, not doubled.
local nfx = #copy.fx
g.renamed = "Phase Align level match"
KEY = ImGui.Key_1; frame_once(); KEY = nil
KEY = ImGui.Key_2; frame_once(); KEY = nil
assert(#copy.fx == nfx and g.on and g.p[0] == 6 and g.renamed == "Amp Align level match", "old level stage reused")
print("ok: level match from Phase Align taken over")

-- Level match off, then on.
CLICK = "###level"; frame_once(); CLICK = nil
assert(not g.on, "level match off")
frame_once(); assert(shown("Level match: off###level"), "button says off")
CLICK = "###level"; frame_once(); CLICK = nil
assert(g.on and g.p[0] == 6, "level match on again")
print("ok: level match toggles")

-- A/B: original keeps the amp and the level, reverts the alignment.
CLICK = "Hearing: corrected"; frame_once(); CLICK = nil
assert(copy.info.D_PLAY_OFFSET == 0 and copy.fx[3].on and g.on, "A/B original")
CLICK = "Hearing: ORIGINAL"; frame_once(); CLICK = nil
assert(math.abs(copy.info.D_PLAY_OFFSET + 0.0001) < 1e-12, "A/B corrected")
print("ok: A/B")

-- A pedal is added inside amp 2's container after it was aligned: "changed since aligned" with its own Align.
local S = require("session")
local Am = require("align")
local rec = Am.decode_track(copy.ext["P_EXT:PhaseAlign_record"])
for _, r in ipairs(rec.amps) do r.chain = S.amp_chain(copy, r.amp_id) end
copy.ext["P_EXT:PhaseAlign_record"] = Am.encode_track(rec)
frame_once(); frame_once()
assert(not shown("changed since aligned"), "unchanged amps: no note")
table.insert(copy.fx[3].kids, 1, FX("VST3: Fuzz Face (X)", { guid = "{FZ}" }))
local clock = os.clock
os.clock = function() return clock() + 100 end -- past the amp list cache
frame_once()
assert(shown("changed since aligned"), "note after the container changed")
local runs = {}
local real_run = S.run
S.run = function(jobs, finish) runs[#runs + 1] = jobs return {}, "Amp Align: test" end
KEY = ImGui.Key_1; frame_once(); KEY = nil -- listening to amp 1
CLICK = "Align###one2"; frame_once(); CLICK = nil
frame_once(); frame_once(); frame_once()
assert(#runs == 1 and #runs[1] == 1 and runs[1][1].amp_id == "{C2}", "only amp 2 measured")
S.run = real_run
table.remove(copy.fx[3].kids, 1)
os.clock = function() return clock() + 200 end
print("ok: Align one changed amp")

-- A container Amp Align made (it knows the amp inside) gets the amp's name in REAPER too; the button shows the
-- pedals after it; a name you give it yourself is kept.
copy.ext["P_EXT:PhaseAlign_amps"] = "@{C2}{VST3: Guitar Rig 7 (Native Instruments)}"
os.clock = function() return clock() + 300 end
frame_once()
assert(copy.fx[3].renamed == "Guitar Rig 7", "container named after its amp in REAPER: " .. copy.fx[3].renamed)
table.insert(copy.fx[3].kids, 1, FX("VST3: Fuzz Face (X)", { guid = "{FZ2}" }))
os.clock = function() return clock() + 310 end
frame_once()
assert(shown("2   Guitar Rig 7 (+ Fuzz Face)###amp2"), "button: amp first, then the pedal")
assert(copy.fx[3].renamed == "Guitar Rig 7", "REAPER name stays the amp's")
copy.fx[3].kids[2].name = "VST3: Guitar Rig 7 Pro (Native Instruments)" -- e.g. another amp chosen inside
os.clock = function() return clock() + 320 end
frame_once()
assert(copy.fx[3].renamed == "Guitar Rig 7 Pro", "name follows the amp")
copy.fx[3].renamed = "My lead tone"
os.clock = function() return clock() + 330 end
frame_once(); frame_once()
assert(copy.fx[3].renamed == "My lead tone" and shown("2   My lead tone###amp2"), "your own name is kept")
table.remove(copy.fx[3].kids, 1)
copy.fx[3].kids[1].name = "VST3: Guitar Rig 7 (Native Instruments)"
copy.fx[3].renamed = ""
copy.ext["P_EXT:PhaseAlign_amps"] = nil
copy.ext["P_EXT:PhaseAlign_names"] = nil
os.clock = function() return clock() + 340 end
frame_once()
print("ok: container names")

-- Amps... popup: leave container 2 out, then choose the GTune plugin as an amp.
POPUP = true
CLICK = "[container]  Guitar Rig 7"; frame_once(); CLICK = nil
assert(copy.ext["P_EXT:PhaseAlign_amps"] == "-{C2}", "container 2 left out: " .. tostring(copy.ext["P_EXT:PhaseAlign_amps"]))
POPUP = false; frame_once()
assert(not shown("Guitar Rig 7###") and shown("Align all amps"), "one amp left; Align all amps still shown (greyed out)")
assert(shown("Only one amp is chosen. To compare, click Amps… and choose another (GTune, Guitar Rig 7)."),
  "hint names the plugins that could be amps")
POPUP = true; CLICK = "GTune##fx"; frame_once(); CLICK = nil; POPUP = false
frame_once()
assert(shown("GTune###"), "plugin chosen as an amp")
print("ok: Amps... choices")

-- Reset: clean slate, level stage gone, record gone, containers stay.
CLICK = "Reset"; frame_once(); CLICK = nil
assert(copy.info.B_PHASE == 0 and copy.info.D_PLAY_OFFSET == 0, "reset offset/polarity")
for _, f in ipairs(copy.fx) do assert(f.renamed ~= "Amp Align level match", "level stage removed") end
assert((copy.ext["P_EXT:PhaseAlign_record"] or "") == "" and #copy.fx == 3, "record gone, containers stay")
print("mock amps test: all passed")
