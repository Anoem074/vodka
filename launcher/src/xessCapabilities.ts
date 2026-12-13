/** Return the actual maximum total-image multiplier reported by libxess_fg. */
export function parseXeSSMaxMultiplier(line: string): number | undefined {
  if (!/XeSS frame generation: runtime capabilities/i.test(line)) return undefined
  const interpolations = /max_supported_interpolations\s*[=:]\s*(\d+)/i.exec(line)
  if (!interpolations) return undefined
  const value = Number(interpolations[1])
  if (!Number.isSafeInteger(value) || value < 0 || !Number.isSafeInteger(value + 1)) return undefined
  return value + 1
}
