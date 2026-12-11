import { useState, type FormEvent } from 'react';
import { createMatch } from '../lib/api';
import type { MatchSetup, TeamKey, TeamSetup } from '../lib/types';
import { go } from '../App';

interface TeamForm {
  name: string;
  short: string;
  color: string;
  players: string;
}

const toTeam = (key: TeamKey, f: TeamForm): TeamSetup => ({
  name: f.name.trim(),
  short: (f.short.trim() || f.name.trim().slice(0, 3)).toUpperCase(),
  color: f.color,
  players: f.players
    .split('\n')
    .map((n) => n.trim())
    .filter(Boolean)
    .map((name, i) => ({ id: `${key}${i + 1}`, name })),
});

export function NewMatch() {
  const [title, setTitle] = useState('');
  const [overs, setOvers] = useState(20);
  const [pps, setPps] = useState(11);
  const [first, setFirst] = useState<TeamKey>('A');
  const [toss, setToss] = useState('');
  const [venue, setVenue] = useState('');
  const [teams, setTeams] = useState<Record<TeamKey, TeamForm>>({
    A: { name: '', short: '', color: '#0f766e', players: '' },
    B: { name: '', short: '', color: '#b91c1c', players: '' },
  });
  const [err, setErr] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const setTeam = (k: TeamKey, patch: Partial<TeamForm>) => setTeams({ ...teams, [k]: { ...teams[k], ...patch } });

  async function submit(e: FormEvent) {
    e.preventDefault();
    setErr(null);
    const setup: MatchSetup = {
      teams: { A: toTeam('A', teams.A), B: toTeam('B', teams.B) },
      oversPerInnings: overs,
      playersPerSide: pps,
      battingFirst: first,
      tossText: toss.trim() || undefined,
      venue: venue.trim() || undefined,
    };
    setBusy(true);
    try {
      const m = await createMatch(title.trim() || `${setup.teams.A.name} vs ${setup.teams.B.name}`, setup);
      go(`/match/${m.id}`);
    } catch (e) {
      setErr((e as Error).message);
      setBusy(false);
    }
  }

  return (
    <div className="page">
      <div className="topbar">
        <h1>New match</h1>
        <button onClick={() => go('/')}>← Back</button>
      </div>
      <form className="stack" onSubmit={submit}>
        <div className="card grid3">
          <div>
            <label>Match title (optional)</label>
            <input value={title} onChange={(e) => setTitle(e.target.value)} placeholder="e.g. Club T20 — Final" />
          </div>
          <div>
            <label>Overs per innings</label>
            <input type="number" min={1} max={90} value={overs} onChange={(e) => setOvers(+e.target.value)} />
          </div>
          <div>
            <label>Players per side</label>
            <input type="number" min={2} max={15} value={pps} onChange={(e) => setPps(+e.target.value)} />
          </div>
          <div>
            <label>Venue (optional)</label>
            <input value={venue} onChange={(e) => setVenue(e.target.value)} />
          </div>
          <div>
            <label>Toss (optional)</label>
            <input value={toss} onChange={(e) => setToss(e.target.value)} placeholder="Lions won the toss and chose to bat" />
          </div>
          <div>
            <label>Batting first</label>
            <select value={first} onChange={(e) => setFirst(e.target.value as TeamKey)}>
              <option value="A">{teams.A.name || 'Team A'}</option>
              <option value="B">{teams.B.name || 'Team B'}</option>
            </select>
          </div>
        </div>
        <div className="grid2">
          {(['A', 'B'] as TeamKey[]).map((k) => (
            <div key={k} className="card stack">
              <h3 style={{ margin: 0 }}>Team {k}</h3>
              <div className="row" style={{ flexWrap: 'nowrap' }}>
                <div style={{ flex: 3 }}>
                  <label>Name</label>
                  <input required value={teams[k].name} onChange={(e) => setTeam(k, { name: e.target.value })} />
                </div>
                <div style={{ flex: 1 }}>
                  <label>Short code</label>
                  <input maxLength={4} value={teams[k].short} onChange={(e) => setTeam(k, { short: e.target.value })} placeholder="ABC" />
                </div>
                <div style={{ flex: 1 }}>
                  <label>Colour</label>
                  <input type="color" value={teams[k].color} onChange={(e) => setTeam(k, { color: e.target.value })} style={{ height: 40, padding: 2 }} />
                </div>
              </div>
              <div>
                <label>Players — one per line, in batting order (optional; you can add names while scoring)</label>
                <textarea rows={11} value={teams[k].players} onChange={(e) => setTeam(k, { players: e.target.value })} />
              </div>
            </div>
          ))}
        </div>
        {err && <div className="error">{err}</div>}
        <button className="primary" disabled={busy}>
          Create match & start scoring
        </button>
      </form>
    </div>
  );
}
