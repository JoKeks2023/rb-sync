export const repo = 'https://github.com/JoKeks2023/rb-sync'
const api = 'https://api.github.com/repos/JoKeks2023/rb-sync'

export interface Release {
  tag_name: string
  published_at: string
  prerelease: boolean
  draft: boolean
  body: string | null
  assets: {name: string, browser_download_url: string, state: string}[]
}
interface Commit {
  sha: string
  commit: {message: string, committer: {date: string}}
}

async function request<T>(path: string): Promise<T[]> {
  // Reuse public responses across page navigations for five minutes.
  const key = api + path
  try {
    const cached = JSON.parse(window.sessionStorage.getItem(key) || 'null')
    if (cached?.expires > Date.now() && Array.isArray(cached.data)) return cached.data
  } catch { /* Storage may be disabled. */ }
  const response = await fetch(api + path, {signal: AbortSignal.timeout(10000)})
  if (!response.ok) throw new Error('GitHub HTTP ' + response.status)
  const data = await response.json()
  if (!Array.isArray(data)) throw new Error('Invalid GitHub response')
  try {
    window.sessionStorage.setItem(key, JSON.stringify({expires: Date.now() + 300000, data}))
  } catch { /* The response still works without storage. */ }
  return data
}

export async function releases() {
  const result: Release[] = []
  for (let page = 1; ; page++) {
    const batch = await request<Release>('/releases?per_page=100&page=' + page)
    result.push(...batch.filter(item => !item.draft && item.published_at))
    if (batch.length < 100) break
  }
  return result.sort((a,b) => Date.parse(b.published_at) - Date.parse(a.published_at))
}

export function featured(items: Release[]) {
  return items.find(item => !item.prerelease) ?? items[0]
}

export function commits() {
  return request<Commit>('/commits?sha=main&per_page=20')
}

export function files(item: Release) {
  return item.assets.filter(asset => asset.state === 'uploaded' &&
    asset.browser_download_url.startsWith(repo + '/releases/download/'))
}
