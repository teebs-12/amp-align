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

-- The user's case: track 9 is the original, 10 the clone; other tracks hold other audio.
do
  local list = {}
  for i = 1, 12 do list[i] = { item("other" .. i .. ".wav", 0) } end
  list[9] = { item("gtr.wav", 4) }
  list[10] = { item("gtr.wav", 4) }
  local p, refs = A.plan(tracks(list), { 10 })
  H.check(#p == 1 and p[1].clone == 10 and p[1].ref == 9, "clone 10 -> reference 9")
  H.check(p[1] and p[1].why == "same audio, same position", "reason: same audio, same position")
  H.check(#refs == 0, "no reference-only tracks")
end

-- Original below the clone.
do
  local p = A.plan(tracks({ { item("x.wav", 0) }, { item("gtr.wav", 0) }, { item("gtr.wav", 0) } }), { 2 })
  H.check(p[1] and p[1].ref == 3, "original below the clone is found")
end

-- Exact copy beats a merely overlapping one, wherever it is.
do
  local p = A.plan(tracks({ { item("gtr.wav", 1) }, { item("gtr.wav", 0) }, { item("x.wav", 0) }, { item("gtr.wav", 0) } }), { 4 })
  H.check(p[1] and p[1].ref == 2, "exact copy preferred over an overlapping one")
end

-- Two exact copies: nearest above wins.
do
  local p = A.plan(tracks({ { item("gtr.wav", 0) }, { item("gtr.wav", 0) }, { item("gtr.wav", 0) } }), { 3 })
  H.check(p[1] and p[1].ref == 2, "tie -> nearest above")
end

-- Two clones of one original, both selected: both use the original.
do
  local p = A.plan(tracks({ { item("gtr.wav", 0) }, { item("gtr.wav", 0) }, { item("gtr.wav", 0) } }), { 3, 2 })
  H.check(#p == 2 and p[1].clone == 2 and p[1].ref == 1 and p[2].clone == 3 and p[2].ref == 1,
    "two selected clones -> the unselected original")
end

-- Original and clone both selected: the topmost is the reference.
do
  local p, refs = A.plan(tracks({ { item("x.wav", 0) }, { item("gtr.wav", 0) }, { item("gtr.wav", 0) } }), { 2, 3 })
  H.check(#p == 1 and p[1].clone == 3 and p[1].ref == 2, "original + clone selected -> topmost is the reference")
  H.check(#refs == 1 and refs[1] == 2, "track 2 reported as reference only")
end

-- No shared audio anywhere: the track above.
do
  local p = A.plan(tracks({ { item("a.wav", 0) }, { item("b.wav", 0) } }), { 2 })
  H.check(p[1] and p[1].ref == 1 and p[1].why:find("track above") == 1, "fallback: track above")
  local p2 = A.plan(tracks({ { item("a.wav", 0) }, { item("b.wav", 0) } }), { 1 })
  H.check(#p2 == 0, "top track with nothing above: no pair")
end

H.done()
