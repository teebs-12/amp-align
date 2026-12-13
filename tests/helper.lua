-- Shared test helpers: module path, assertions, a seeded random generator, a guitar-like test signal and an
-- exact (band-limited) fractional delay.
package.path = "lib/?.lua;" .. package.path

local FFT = require("fft")

local H = {}
local failures = 0

function H.check(cond, msg)
  if not cond then
    failures = failures + 1
    io.write("  FAIL: ", msg, "\n")
  end
end

function H.near(a, b, tol, msg)
  H.check(a ~= nil and math.abs(a - b) <= tol,
    string.format("%s: got %s, want %.4f +/- %.4f", msg, a and string.format("%.4f", a) or "nil", b, tol))
end

function H.done()
  if failures > 0 then
    io.write(failures, " failure(s)\n")
    os.exit(1)
  end
  io.write("all passed\n")
end

-- Park-Miller LCG: deterministic across Lua versions.
function H.rng(seed)
  local s = seed
  return function()
    s = (s * 16807) % 2147483647
    return s / 2147483647
  end
end

-- n samples (a power of two) of a strummed, guitar-like signal at srate: a power chord every 0.4 s, harmonics
-- up to 5 kHz falling off as 1/h, a 4 ms attack and an exponential decay. Silent for the first 0.1 s and the
-- last 0.2 s, so a circular delay of up to 100 ms wraps nothing.
function H.guitar(srate, n, seed)
  local rnd = H.rng(seed or 7)
  local roots = { 82.41, 110.0, 146.83, 196.0, 98.0, 123.47, 164.81, 73.42 }
  local out = {}
  for i = 1, n do out[i] = 0 end
  local last = n - math.floor(0.2 * srate)
  local t0 = 0.1
  while true do
    local start = math.floor(t0 * srate) + 1
    if start >= last then break end
    local f0 = roots[math.floor(rnd() * #roots) + 1]
    local decay = 2 + 4 * rnd()
    local stop = math.min(last, start + math.floor(0.8 * srate))
    for _, f in ipairs({ f0, f0 * 1.4983 }) do
      local h = 1
      while f * h < 5000 do
        local amp = (1 / h) * (0.6 + 0.4 * rnd()) * 0.05
        local ph = rnd() * 2 * math.pi
        local w = 2 * math.pi * f * h / srate
        local cr, ci = math.cos(w), math.sin(w)
        local zr, zi = math.cos(ph), math.sin(ph)
        local env, att = 0, 1 / (0.004 * srate)
        local dec = math.exp(-decay / srate)
        local g = 1
        for i = start, stop do
          local k = i - start
          env = (k * att < 1 and k * att or 1) * g
          g = g * dec
          out[i] = out[i] + amp * env * zi
          zr, zi = zr * cr - zi * ci, zr * ci + zi * cr
        end
        h = h + 1
      end
    end
    t0 = t0 + 0.4
  end
  return out
end

-- buf delayed by d samples (fractional allowed), exactly, by a phase shift in the frequency domain.
function H.delay(buf, d)
  local n = #buf
  local re, im = {}, {}
  for i = 1, n do re[i], im[i] = buf[i], 0 end
  FFT.fft(re, im, n)
  for k = 0, n - 1 do
    local f = k <= n // 2 and k or k - n
    local a = -2 * math.pi * f * d / n
    if k == n // 2 then a = 0 end -- Nyquist: keep it real
    local c, s = math.cos(a), math.sin(a)
    local r, i = re[k + 1], im[k + 1]
    re[k + 1], im[k + 1] = r * c - i * s, r * s + i * c
  end
  FFT.fft(re, im, n, true)
  local out = {}
  for i = 1, n do out[i] = re[i] / n end
  return out
end

-- buf with the phase of every frequency rotated by deg (positive frequencies advanced by deg).
function H.rotate(buf, deg)
  local n = #buf
  local re, im = {}, {}
  for i = 1, n do re[i], im[i] = buf[i], 0 end
  FFT.fft(re, im, n)
  local p = math.rad(deg)
  for k = 1, n - 1 do
    local a = (k < n // 2) and p or ((k > n // 2) and -p or 0)
    local c, s = math.cos(a), math.sin(a)
    local r, i = re[k + 1], im[k + 1]
    re[k + 1], im[k + 1] = r * c - i * s, r * s + i * c
  end
  FFT.fft(re, im, n, true)
  local out = {}
  for i = 1, n do out[i] = re[i] / n end
  return out
end

function H.scale(buf, g)
  local out = {}
  for i = 1, #buf do out[i] = buf[i] * g end
  return out
end

-- One-pole low-pass at fc Hz (a crude "darker amp": it also shifts phase a little).
function H.lowpass(buf, fc, srate)
  local a = math.exp(-2 * math.pi * fc / srate)
  local out, y = {}, 0
  for i = 1, #buf do
    y = (1 - a) * buf[i] + a * y
    out[i] = y
  end
  return out
end

function H.noise(n, seed, amp)
  local rnd = H.rng(seed)
  local out = {}
  for i = 1, n do out[i] = (rnd() * 2 - 1) * (amp or 0.1) end
  return out
end

return H
