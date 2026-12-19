import { useState, useEffect } from 'react'

const messages = [
  'Starte die Simulation, um dein Set vom Studio zum Gig zu übertragen.',
  'Publish · Der Studio-Mac speichert Library und Musik als eine Version auf dem NAS.',
  'Pull · Der Gig-Mac lädt diese Version vom NAS.',
  'Demo abgeschlossen. Beide Macs haben jetzt dieselbe Library.',
]

export default function SyncDemo() {
  const [step, setStep] = useState(0)
  const running = step === 1 || step === 2
  useEffect(() => {
    if (!running) return
    const timer = setTimeout(() => setStep(step + 1), 2100)
    return () => clearTimeout(timer)
  }, [step, running])

  return (
    <section id="demo">
      <div className="bar"><strong>Sync-Demo</strong><button type="button" disabled={running} onClick={() => setStep(1)}>{running ? "Sync läuft …" : step === 3 ? "Erneut starten ↻" : "Sync starten →"}</button></div>
      <div className="route">
        <div className={step >= 1 ? "done" : ""}><svg aria-hidden="true" viewBox="0 0 40 40"><rect x="3" y="5" width="34" height="24" rx="3"/><path d="M20 29v6m-7 0h14"/></svg>Studio-Mac</div>
        <i className={step >= 1 ? "active" : ""} />
        <div className={step >= 2 ? "done" : ""}><svg aria-hidden="true" viewBox="0 0 40 40"><rect x="4" y="6" width="32" height="13" rx="3"/><rect x="4" y="21" width="32" height="13" rx="3"/><path d="M10 12.5h1m-1 15h1m12-15h7m-7 15h7"/></svg>NAS</div>
        <i className={step >= 2 ? "active" : ""} />
        <div className={step >= 3 ? "done" : ""}><svg aria-hidden="true" viewBox="0 0 40 40"><rect x="6" y="7" width="28" height="21" rx="2"/><path d="M6 28l-4 4q0 2 3 2h30q3 0 3-2l-4-4"/></svg>Gig-Mac</div>
      </div>
      <p role="status">{messages[step]}</p>
    </section>
  )
}
