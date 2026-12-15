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
  local r = {
    run = "abc-123", ref_guid = "{MASTER-GUID}", why = "chosen by you", status = "weak", srate = 44100,
    change_s = -0.000731, match = 0.6512, range = "12.0–20.0 s (busiest part)",
    notes = { "still 0.40 samples off\nafter 4 tries", "a | b" },
    orig = { offset = 0, flag = 1, phase = 0 }, fixed = { offset = -0.000731, flag = 0, phase = 1 },
    rot = -37, rot_touched = true, rot_added = false, rot_start = { v = 12.5, on = false },
    an = { "not saved" },
  }
  local d = A.decode_record(A.encode_record(r))
  H.check(d ~= nil, "record decodes")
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
  H.check(d.rot_start and d.rot_start.v == 12.5 and d.rot_start.on == false, "record: rotator as found")
  H.check(d.an == nil and d.srate == 44100, "record: measuring data not saved")
  local r2 = { ref_guid = "{M}", orig = { offset = 0, flag = 0, phase = 0 }, fixed = { offset = 0, flag = 0, phase = 0 } }
  local d2 = A.decode_record(A.encode_record(r2))
  H.check(d2 and d2.match == nil and d2.rot_start == nil and d2.range == nil and not d2.flipped, "record: empty fields")
  H.check(A.decode_record("") == nil and A.decode_record("v=2\nmaster=x") == nil, "record: junk is ignored")
  -- Same sound, written differently: 96 samples = 2 ms at 48 kHz; a bypassed offset = no offset.
  H.check(A.same_fix({ offset = 96, flag = 2, phase = 0 }, { offset = 0.002, flag = 0, phase = 0 }, 48000), "same fix: samples")
  H.check(A.same_fix({ offset = 0.004, flag = 1, phase = 1 }, { offset = 0, flag = 0, phase = 1 }, 48000), "same fix: bypassed")
  H.check(not A.same_fix({ offset = 0, flag = 0, phase = 1 }, { offset = 0, flag = 0, phase = 0 }, 48000), "same fix: polarity")
end

H.done()
