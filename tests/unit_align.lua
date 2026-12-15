-- Unit tests for lib/align.lua: reference picking, offset maths and sign convention, verdicts, wording.
local H = dofile("tests/helper.lua")
local A = require("align")

-- Offsets
H.near(A.effective_offset(0.002, 0, 48000), 0.002, 1e-12, "offset in seconds")
H.near(A.effective_offset(96, 2, 48000), 0.002, 1e-12, "offset in samples")
H.near(A.effective_offset(0.002, 1, 48000), 0, 1e-12, "bypassed offset")
H.near(A.effective_offset(96, 3, 48000), 0, 1e-12, "bypassed offset in samples")
H.check(A.active_flag(3) == 0 and A.active_flag(7) == 4 and A.active_flag(0) == 0, "active flag clears bits 1 and 2")
-- A clone that is 48 samples late must be pulled 1 ms earlier.
H.near(A.new_offset(0, 48, 48000), -0.001, 1e-12, "late clone -> negative offset")
H.near(A.new_offset(-0.001, -24, 48000), -0.0005, 1e-12, "early clone -> offset moves later")

-- Verdicts
H.check(A.verdict(nil) == "no_signal", "verdict: nothing measured")
H.check(A.verdict({ match = 0.95, confidence = 0.6 }) == "ok", "verdict: ok")
H.check(A.verdict({ match = 0.45, confidence = 0.4 }) == "weak", "verdict: weak")
H.check(A.verdict({ match = 0.1, confidence = 0.6 }) == "unclear", "verdict: low match")
H.check(A.verdict({ match = 0.9, confidence = 0.01 }) == "unclear", "verdict: no clear peak")

-- Wording
local MINUS = "\u{2212}"
H.check(A.describe(-0.00073, true, 48000) == "moved " .. MINUS .. "0.73 ms (" .. MINUS .. "35.0 samples) earlier, polarity flipped",
  "describe: earlier + flipped: " .. A.describe(-0.00073, true, 48000))
H.check(A.describe(0.000001, false, 48000) == "timing already lined up, polarity unchanged",
  "describe: nothing to do: " .. A.describe(0.000001, false, 48000))
H.check(A.describe(0.001, false, 48000):find("%+1%.00 ms %(%+48%.0 samples%) later") ~= nil,
  "describe: later: " .. A.describe(0.001, false, 48000))

-- Reference picking
local function item(file, pos, len, offs) return { file = file, pos = pos, len = len or 10, offs = offs or 0 } end
local function tracks(list)
  local out = {}
  for i, items in ipairs(list) do out[i] = { index = i, name = "T" .. i, items = items } end
  return out
end

-- The user's case: track 9 is the master, 10 the copy; other tracks hold other audio.
do
  local list = {}
  for i = 1, 12 do list[i] = { item("other" .. i .. ".wav", 0) } end
  list[9] = { item("gtr.wav", 4) }
  list[10] = { item("gtr.wav", 4) }
  local p, master = A.plan(tracks(list), { 9 })
  H.check(master == 9, "selected track 9 is the master")
  H.check(#p == 1 and p[1].clone == 10 and p[1].ref == 9, "master 9 -> copy 10 aligned to it")
  H.check(p[1] and p[1].why == "same audio, same position", "reason: same audio, same position")
  -- Selecting the copy instead makes the copy the master (the selected track is never changed).
  local p2, m2 = A.plan(tracks(list), { 10 })
  H.check(m2 == 10 and #p2 == 1 and p2[1].clone == 9, "selected 10 -> 9 is aligned to it")
end

-- Several copies of the master, above and below, overlapping ones included; other audio left alone.
do
  local p = A.plan(tracks({ { item("gtr.wav", 1) }, { item("gtr.wav", 0) }, { item("x.wav", 0) },
    { item("gtr.wav", 0) }, { item("gtr.wav", 50) } }), { 2 })
  local got = {}
  for _, q in ipairs(p) do got[#got + 1] = q.clone end
  H.check(table.concat(got, ",") == "1,4", "copies of track 2: 1 (overlapping) and 4 (exact), got " .. table.concat(got, ","))
  H.check(p[2] and p[2].why == "same audio, same position" and p[1].why == "same audio file", "reasons per copy")
end

-- Master plus chosen tracks: the topmost selected is the master, the rest are aligned to it, whatever they play.
do
  local p, master = A.plan(tracks({ { item("x.wav", 0) }, { item("gtr.wav", 0) }, { item("gtr.wav", 0) },
    { item("re-amp.wav", 0) } }), { 4, 2 })
  H.check(master == 2, "topmost selected is the master")
  H.check(#p == 1 and p[1].clone == 4 and p[1].ref == 2 and p[1].why == "selected with it",
    "only the other selected track is aligned (track 3 left alone)")
end

-- No copies anywhere.
do
  local p, master = A.plan(tracks({ { item("a.wav", 0) }, { item("b.wav", 0) } }), { 1 })
  H.check(master == 1 and #p == 0, "no copies: nothing to align")
  local p2, m2 = A.plan(tracks({ { item("a.wav", 0) } }), {})
  H.check(m2 == nil and #p2 == 0, "nothing selected")
end

-- The record saved on the copy track survives a round trip.
do
  local orig = { offset = 0, flag = 1, phase = 0 }
  local r = {
    amp_id = "{AMP-1}", amp_label = "Ampknob - Trivium Rhythm", run = "abc-123", ref_guid = "{MASTER-GUID}",
    why = "chosen by you", status = "weak", srate = 44100,
    change_s = -0.000731, match = 0.6512, range = "12.0–20.0 s (busiest part)",
    notes = { "still 0.40 samples off\nafter 4 tries", "a | b" },
    orig = orig, fixed = { offset = -0.000731, flag = 0, phase = 1 },
    rot = -37, rot_touched = true, rot_added = false, rot_start = { v = 12.5, on = false }, level_db = 1.53,
    an = { "not saved" },
  }
  local t = A.track_put(nil, r)
  local t2 = A.decode_track(A.encode_track(t))
  H.check(t2 ~= nil and #t2.amps == 1, "record decodes")
  H.check(t2.master == "{MASTER-GUID}" and t2.orig.flag == 1 and not t2.rot_added, "record: shared fields")
  H.check(t2.rot_start and t2.rot_start.v == 12.5 and t2.rot_start.on == false, "record: rotator as found")
  local d = A.track_rows(t2)[1]
  H.check(d.amp_id == "{AMP-1}" and d.amp_label == "Ampknob - Trivium Rhythm", "record: amp")
  H.check(d.run == r.run and d.ref_guid == r.ref_guid and d.why == r.why and d.status == "weak", "record: ids, status")
  H.near(d.change_s, r.change_s, 1e-12, "record: change")
  H.near(d.match, r.match, 1e-12, "record: match")
  H.check(d.range == r.range, "record: range")
  H.check(#d.notes == 2 and d.notes[1] == "still 0.40 samples off after 4 tries" and d.notes[2] == "a / b",
    "record: notes stay one line each")
  H.check(d.orig.offset == 0 and d.orig.flag == 1 and d.orig.phase == 0, "record: original settings")
  H.near(d.fixed.offset, -0.000731, 1e-15, "record: corrected offset")
  H.check(d.fixed.flag == 0 and d.fixed.phase == 1 and d.flipped, "record: corrected polarity")
  H.check(d.rot == -37 and d.rot_touched and not d.rot_added, "record: rotation")
  H.near(d.level_db, 1.53, 1e-12, "record: level")
  H.check(d.gain_db == 0 and d.vs_ref == 0 and d.is_ref, "record: the only amp is the level reference, no gain")
  H.check(d.an == nil and d.srate == 44100, "record: measuring data not saved")

  -- A second amp joins; re-aligning the first replaces it; the shared original stays.
  local r2 = { amp_id = "{AMP-2}", amp_label = "Guitar Rig 7", ref_guid = "{MASTER-GUID}", orig = orig,
    rot_added = true, fixed = { offset = -0.0012, flag = 0, phase = 0 }, level_db = -30 }
  t = A.track_put(t2, r2)
  local r1b = A.track_rows(A.decode_track(A.encode_track(t)))
  H.check(#r1b == 2 and r1b[1].amp_id == "{AMP-1}" and r1b[2].amp_id == "{AMP-2}", "record: two amps")
  H.check(r1b[1].rot_added and r1b[2].rot_added, "record: shared rotator flag reaches every amp")
  H.check(r1b[1].gain_db == 0 and r1b[1].is_ref, "record: first amp is the level reference")
  H.near(r1b[2].vs_ref, -31.53, 1e-9, "record: second amp compared with the reference")
  H.check(r1b[2].gain_db == 24, "record: quieter amp brought up, by at most 24 dB")
  -- The reference is the first amp of the list that has a reading; louder amps are turned down, quieter ones up.
  local function rows() return { { amp_id = "a", level_db = 2 }, { amp_id = "b", level_db = -1.5 }, { amp_id = "c" },
    { amp_id = "d", level_db = 40 }, { amp_id = "", level_db = 9 } } end
  local x = rows()
  A.level_gains(x, { "c", "b", "a", "d" })
  H.check(x[2].is_ref and x[2].gain_db == 0, "level reference: first amp in the list with a reading (c has none)")
  H.check(x[1].gain_db == -3.5 and x[1].vs_ref == 3.5, "louder amp turned down to the reference")
  H.check(x[4].gain_db == -24, "much louder amp turned down by at most 24 dB")
  H.check(x[3].gain_db == nil and x[5].gain_db == nil, "no reading / whole-track result: no gain")
  local y = rows()
  A.level_gains(y, { "a", "b", "c", "d" })
  H.check(y[1].is_ref and y[2].gain_db == 3.5, "quieter amp brought up to the reference")
  local z = rows()
  A.level_gains(z, { "a", "b", "c", "d", "new" })
  H.check(z[1].is_ref, "adding an amp at the end doesn't change the reference")
  local again = { amp_id = "{AMP-1}", ref_guid = "{MASTER-GUID}", orig = orig, fixed = { offset = 0, flag = 0, phase = 0 } }
  t = A.track_put(t, again)
  H.check(#t.amps == 2, "record: re-aligned amp replaced, not added")
  -- A different master starts again; whole-track and per-amp results don't mix.
  H.check(#A.track_put(t, { amp_id = "{AMP-1}", ref_guid = "{OTHER}", orig = orig, fixed = orig }).amps == 1,
    "record: new master starts again")
  H.check(#A.track_put(t, { amp_id = "", ref_guid = "{MASTER-GUID}", orig = orig, fixed = orig }).amps == 1,
    "record: whole-track result replaces amp results")

  -- 0.5/0.6 records (one result for the whole track) still read.
  local old = "v=1\nrun=x\nmaster={M}\nwhy=w\nstatus=done\nsrate=48000\nchange=-0.0005\nmatch=0.7\nrange=\n" ..
    "notes=\norig=0,0,0\nfixed=-0.0005,0,1\nrot=0\nrot_touched=0\nrot_added=1\nrot_start="
  local o = A.decode_track(old)
  H.check(o and #o.amps == 1 and o.amps[1].amp_id == "" and o.rot_added and o.master == "{M}", "record: v1 reads")
  local or1 = A.track_rows(o)[1]
  H.check(or1.flipped and or1.match == 0.7 and or1.range == nil and or1.level_db == nil, "record: v1 fields")
  H.check(A.decode_track("") == nil and A.decode_track("v=3\nmaster=x") == nil, "record: junk is ignored")
  -- Same sound, written differently: 96 samples = 2 ms at 48 kHz; a bypassed offset = no offset.
  H.check(A.same_fix({ offset = 96, flag = 2, phase = 0 }, { offset = 0.002, flag = 0, phase = 0 }, 48000), "same fix: samples")
  H.check(A.same_fix({ offset = 0.004, flag = 1, phase = 1 }, { offset = 0, flag = 0, phase = 1 }, 48000), "same fix: bypassed")
  H.check(not A.same_fix({ offset = 0, flag = 0, phase = 1 }, { offset = 0, flag = 0, phase = 0 }, 48000), "same fix: polarity")
end

H.done()
