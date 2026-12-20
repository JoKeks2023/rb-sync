import test from 'node:test'
import assert from 'node:assert/strict'
import { featured, releases, files, repo } from '../src/github.ts'

test('older versions, drafts and prereleases across multiple pages', async t => {
  const stable = {tag_name: 'v1', published_at: '2025-01-02'}
  const preview = {tag_name: 'v2-beta', published_at: '2025-01-03', prerelease: true}
  const older = {tag_name: 'v0', published_at: '2025-01-01'}
  const pages = [[preview, ...Array(99).fill({...preview, draft: true})], [older, stable]]
  t.mock.method(globalThis, 'fetch', async url => {
    const page = Number(new URL(url).searchParams.get('page'))
    return Response.json(pages[page - 1])
  })
  const items = await releases()
  assert.deepEqual(items, [preview, stable, older])
  assert.deepEqual(featured(items), stable)
  assert.equal(featured([preview]), preview)
  assert.equal(featured([]), undefined)
})

test('only completed project assets are linked', () => {
  const asset = name => ({name, state:'uploaded', browser_download_url:repo+'/releases/download/v1/'+name})
  const valid = [asset('mac.zip'), asset('mac.dmg')]
  assert.deepEqual(files({assets: [...valid, {...asset('partial'), state:'new'},
    {...asset('other'), browser_download_url:'https://example.org/'}]}), valid)
})

test('a failed request is distinct from an empty release list', async t => {
  t.mock.method(globalThis, 'fetch', async () => new Response(null, {status:403}))
  await assert.rejects(releases(), /403/)
})
