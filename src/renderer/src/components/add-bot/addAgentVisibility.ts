/** Presentation only: account and adapter identities are not changed. */
export function splitAddAgentPlatforms<T extends { id: string }>(platforms: readonly T[]): { primary: T[]; more: T[] } {
  const primary: T[] = []
  const more: T[] = []
  for (const platform of platforms) {
    ;(platform.id === 'antigravity' ? more : primary).push(platform)
  }
  return { primary, more }
}
