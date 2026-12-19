import { describe, expect, it } from 'vitest'
import { codexPreviewEmptyMessage } from './codexPreview'

describe('Codex preview list states', () => {
  it('does not claim that history is absent when more results may exist', () => {
    expect(codexPreviewEmptyMessage(true)).toBe('No matching Codex sessions on this page. More results may exist.')
    expect(codexPreviewEmptyMessage(false)).toBe('No existing Codex sessions were found in this project.')
  })
})
