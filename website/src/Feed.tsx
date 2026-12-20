import { useEffect, useState } from 'react'
import { commits, featured, files, releases, repo, type Release } from './github'

type View = 'header' | 'downloads' | 'changelog'
type Data = Awaited<ReturnType<typeof releases>>
type History = Awaited<ReturnType<typeof commits>>

// All islands on the same page share one GitHub request.
let pending: Promise<Data> | undefined
const date = (value: string) => new Date(value).toLocaleDateString('de-DE', {timeZone:'UTC'})

function Files({item}: {item: Release}) {
  return <div className="files">
    {files(item).map(asset =>
      <a key={asset.name} href={asset.browser_download_url}>{asset.name} ↓</a>)}
    <a href={repo + '/archive/refs/tags/' + encodeURIComponent(item.tag_name) + '.zip'}>Quellcode (ZIP)</a>
  </div>
}

function Entry({item, downloads, compact}: {item: Release, downloads: boolean, compact: boolean}) {
  const tag = repo + '/releases/tag/' + encodeURIComponent(item.tag_name)
  return <article>
    <div>
      <strong><a href={tag}>{item.tag_name}</a>{item.prerelease && ' · Vorabversion'}</strong>
      <time dateTime={item.published_at}>{date(item.published_at)}</time>
    </div>
    {downloads ? <Files item={item}/> :
      <p className={compact ? 'excerpt' : 'notes'}>{item.body?.trim() || 'Keine Versionshinweise hinterlegt.'}</p>}
  </article>
}

export default function Feed({view, compact = false}: {view: View, compact?: boolean}) {
  const [items, setItems] = useState<Data>()
  const [history, setHistory] = useState<History>()
  const [failed, setFailed] = useState(false)
  useEffect(() => {
    pending ??= releases()
    pending.then(async data => {
      setItems(data)
      if (!data.length && view === 'changelog') setHistory(await commits())
    }).catch(() => setFailed(true))
  }, [view])

  const current = items && featured(items)
  if (view === 'header') return <div className="build">
    <b>{current?.tag_name}</b>
    <span>{current ? (current.prerelease ? 'Vorabversion' : 'Release') : items ? 'Entwicklung' : 'macOS'}</span>
  </div>

  const downloads = view === 'downloads'
  if (failed) return <p className="note">Daten nicht verfügbar. <a href={repo + (items ? '/commits/main/' : '/releases')}>Auf GitHub ansehen ↗</a></p>
  if (!items) return <p className="note" role="status">GitHub-Daten werden geladen …</p>
  if (!current) {
    if (downloads) return <p className="note">Noch keine Releases veröffentlicht.</p>
    return <>
      <p className="note">Entwicklung · letzte Änderungen auf main</p>
      {history?.slice(0, compact ? 4 : 20).map(({sha, commit}) =>
        <article key={sha}>
          <div><a href={repo + '/commit/' + sha}>{sha.slice(0,7)}</a><time>{date(commit.committer.date)}</time></div>
          <p>{commit.message.split('\n')[0]}</p>
        </article>)}
      {!compact && <a className="more" href={repo + '/commits/main/'}>Alle Commits ↗</a>}
    </>
  }

  if (downloads) return <>
    <p className="note">{current.prerelease ? 'Neueste Vorabversion' : 'Aktuelle stabile Version'}</p>
    <Entry item={current} downloads compact={compact}/>
    {!compact && items.length > 1 && <>
      <h2>Weitere Versionen</h2>
      {items.filter(item => item !== current).map(item =>
        <Entry key={item.tag_name} item={item} downloads compact={false}/>)}
    </>}
  </>
  return <>{items.slice(0, compact ? 3 : undefined).map(item =>
    <Entry key={item.tag_name} item={item} downloads={false} compact={compact}/>)}</>
}
