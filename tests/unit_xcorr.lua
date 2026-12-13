-- Unit tests for lib/xcorr.lua (and lib/fft.lua): known delays and polarity on a guitar-like signal.
local H = dofile("tests/helper.lua")
local FFT = require("fft")
local X = require("xcorr")

-- FFT round trip and a known bin.
do
  local n = 64
  local re, im = {}, {}
  for i = 1, n do re[i], im[i] = math.cos(2 * math.pi * 5 * (i - 1) / n), 0 end
  FFT.fft(re, im, n)
  H.near(re[6], n / 2, 1e-9, "FFT: cosine lands in bin 5")
  H.near(re[n - 4], n / 2, 1e-9, "FFT: and its mirror")
  FFT.fft(re, im, n, true)
  H.near(re[3] / n, math.cos(2 * math.pi * 5 * 2 / n), 1e-12, "FFT: inverse restores the signal")
end

local SR = 48000
local N = 1 << 18 -- 5.46 s
local t = os.clock()
local ref = H.guitar(SR, N, 7)
io.write(string.format("  (test signal: %.2f s)\n", os.clock() - t))

local function case(name, sig, want_lag, want_pol, tol)
  local c0 = os.clock()
  local m, why = X.measure(ref, sig, SR)
  local secs = os.clock() - c0
  H.check(m ~= nil, name .. ": got a measurement (" .. tostring(why) .. ")")
  if not m then return end
  H.near(m.lag, want_lag, tol or 0.1, name .. ": lag (samples)")
  H.check(m.polarity == want_pol, string.format("%s: polarity %d, want %d", name, m.polarity, want_pol))
  io.write(string.format("  %-34s lag %8.3f  pol %2d  match %.3f  conf %.3f  windows %d  (%.2f s)\n",
    name, m.lag, m.polarity, m.match, m.confidence, m.windows, secs))
  return m
end

local m = case("identical", ref, 0, 1)
H.check(m and m.match > 0.99, "identical: match about 1")
case("late 1.5 ms", H.delay(ref, 72), 72, 1)
case("late 0.37 samples", H.delay(ref, 0.37), 0.37, 1)
case("early 2 ms", H.delay(ref, -96), -96, 1)
case("late 10.3 samples, inverted", H.scale(H.delay(ref, 10.3), -1), 10.3, -1)
case("late 33.7 ms, quieter", H.scale(H.delay(ref, 1617.6), 0.2), 1617.6, 1)
m = case("darker tone, inverted, late 30", H.scale(H.lowpass(H.delay(ref, 30), 1500, SR), -0.8), 30, -1, 6)
H.check(m and m.match > 0.6, "darker tone: still a good match")

-- Noise on top of the clone (a noisy amp sim).
do
  local d = H.delay(ref, 12.25)
  local nz = H.noise(N, 3, 0.02)
  for i = 1, N do d[i] = d[i] + nz[i] end
  case("late 12.25 plus noise", d, 12.25, 1, 0.2)
end

-- Nothing in common: must not look like an answer.
do
  local m2 = X.measure(H.noise(N, 11, 0.1), H.noise(N, 12, 0.1), SR)
  H.check(m2 ~= nil, "unrelated noise: measured")
  if m2 then
    io.write(string.format("  %-34s match %.3f  conf %.3f\n", "unrelated noise", m2.match, m2.confidence))
    H.check(m2.match < 0.2, "unrelated noise: low match")
  end
end

-- Silence and too-short input.
do
  local z = {}
  for i = 1, N do z[i] = 0 end
  local m3, why = X.measure(z, z, SR)
  H.check(m3 == nil and why == "silent", "silence: reported as silent")
  local short = {}
  for i = 1, 1000 do short[i] = ref[i] end
  local m4, why4 = X.measure(short, short, SR)
  H.check(m4 == nil and why4 == "too_short", "short input: reported as too short")
end

-- Phase rotation: predict the match at any rotation from one measurement, and find the best one.
do
  local function rot_case(name, sig, want_angle, want_lag)
    local m = X.measure(ref, sig, SR)
    H.check(m ~= nil, name .. ": measured")
    if not m then return end
    local an = X.analytic(m.spectrum, 480)
    local da = (X.angle(an, want_lag) - want_angle + 540) % 360 - 180
    H.near(da, 0, 2, name .. ": angle of c at the true lag (difference, wrapped)")
    local phi, lag, v = X.best_rotation(an, 0, 24)
    local want_phi = -want_angle
    if want_phi >= 180 then want_phi = want_phi - 360 end
    if want_phi < -180 then want_phi = want_phi + 360 end
    H.near(phi, want_phi, 1.01, name .. ": best rotation undoes it")
    H.near(lag, want_lag, 0.15, name .. ": best lag")
    H.check(v > 0.98, string.format("%s: match after the best rotation %.3f", name, v))
    -- Prediction vs. the real thing: rotate the clone by 30 degrees for real and measure.
    local m2 = X.measure(ref, H.rotate(sig, 30), SR)
    local real = X.rotated(X.analytic(m2.spectrum, 480), 0, want_lag)
    H.near(X.rotated(an, 30, want_lag), real, 0.01, name .. ": predicted match at +30 deg")
    io.write(string.format("  %-34s angle %7.2f  best %4d deg at lag %6.3f  match %.3f\n",
      name, X.angle(an, want_lag), phi, lag, v))
  end
  rot_case("rotated 40 deg", H.rotate(ref, 40), 40, 0)
  rot_case("rotated -120 deg, late 3.3", H.delay(H.rotate(ref, -120), 3.3), -120, 3.3)
  rot_case("rotated 180 deg (= inverted)", H.scale(ref, -1), 180, 0)
  -- Darker tone: the best rotation must beat no rotation.
  local dark = H.lowpass(ref, 1500, SR)
  local m = X.measure(ref, dark, SR)
  local an = X.analytic(m.spectrum, 480)
  local phi, lag, v = X.best_rotation(an, 0, 24)
  H.check(v >= X.rotated(an, 0, 0) - 1e-9, "darker tone: best rotation is at least as good as none")
  io.write(string.format("  %-34s none %.3f  best %4d deg at lag %6.3f  match %.3f\n",
    "darker tone", X.rotated(an, 0, 0), phi, lag, v))
end

-- 96 kHz: bigger FFT for the same ±50 ms.
do
  local r96 = H.guitar(96000, 1 << 19, 5)
  local m5 = X.measure(r96, H.scale(H.delay(r96, 200.4), -1), 96000)
  H.check(m5 ~= nil, "96 kHz: measured")
  if m5 then
    H.near(m5.lag, 200.4, 0.1, "96 kHz: lag")
    H.check(m5.polarity == -1, "96 kHz: inverted")
  end
end

H.done()
