-- Phase Align: in-place radix-2 complex FFT on two plain Lua arrays (real and imaginary parts, 1-based).
-- Plans (bit-reversal table and twiddles) are cached per size. No REAPER calls: unit-tested outside REAPER.

local M = {}

local plans = {}

local function plan(n)
  local p = plans[n]
  if p then return p end
  local bits = 0
  while (1 << bits) < n do bits = bits + 1 end
  assert((1 << bits) == n, "FFT size must be a power of two")
  local rev = {}
  for i = 0, n - 1 do
    local r, x = 0, i
    for _ = 1, bits do
      r = (r << 1) | (x & 1)
      x = x >> 1
    end
    rev[i + 1] = r + 1
  end
  local cs, sn = {}, {}
  for k = 0, n // 2 - 1 do
    cs[k + 1] = math.cos(2 * math.pi * k / n)
    sn[k + 1] = math.sin(2 * math.pi * k / n)
  end
  p = { rev = rev, cos = cs, sin = sn }
  plans[n] = p
  return p
end

-- Transform re/im (length n, a power of two) in place. Forward uses e^(-i...); inverse (inv = true) uses e^(+i...)
-- and is not scaled: divide by n afterwards.
function M.fft(re, im, n, inv)
  local p = plan(n)
  local rev, cs, sn = p.rev, p.cos, p.sin
  for i = 1, n do
    local j = rev[i]
    if j > i then
      re[i], re[j] = re[j], re[i]
      im[i], im[j] = im[j], im[i]
    end
  end
  local sign = inv and 1 or -1
  local size = 2
  while size <= n do
    local half = size // 2
    local step = n // size
    for start = 1, n, size do
      local k = 1
      for j = start, start + half - 1 do
        local wr, wi = cs[k], sign * sn[k]
        local l = j + half
        local xr, xi = re[l], im[l]
        local tr = wr * xr - wi * xi
        local ti = wr * xi + wi * xr
        local ur, ui = re[j], im[j]
        re[j], im[j] = ur + tr, ui + ti
        re[l], im[l] = ur - tr, ui - ti
        k = k + step
      end
    end
    size = size * 2
  end
end

return M
