import { useEffect, useState } from 'react';
import { deleteMatch, listMatches, type MatchRow } from '../lib/api';
import { supabase } from '../lib/supabase';
import { go } from '../App';

export function Matches({ email }: { email: string }) {
  const [rows, setRows] = useState<MatchRow[] | null>(null);
  const [err, setErr] = useState<string | null>(null);

  const load = () => listMatches().then(setRows).catch((e) => setErr(String(e.message ?? e)));
  useEffect(() => {
    load();
  }, []);

  async function remove(m: MatchRow) {
    if (!confirm(`Delete "${m.title}" and all its balls? This cannot be undone.`)) return;
    try {
      await deleteMatch(m.id);
      load();
    } catch (e) {
      setErr((e as Error).message);
    }
  }

  return (
    <div className="page">
      <div className="topbar">
        <h1>🏏 Matches</h1>
        <div className="row">
          <span className="muted">{email}</span>
          <button onClick={() => supabase.auth.signOut()}>Sign out</button>
          <button className="primary" onClick={() => go('/new')}>
            + New match
          </button>
        </div>
      </div>
      {err && <div className="error">{err}</div>}
      <div className="card">
        {!rows ? (
          <span className="muted">Loading…</span>
        ) : rows.length === 0 ? (
          <span className="muted">No matches yet. Create one to start scoring.</span>
        ) : (
          <table>
            <thead>
              <tr>
                <th>Match</th>
                <th>Score</th>
                <th>Status</th>
                <th>Updated</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {rows.map((m) => (
                <tr key={m.id}>
                  <td>
                    <a href={`#/match/${m.id}`}>{m.title}</a>
                  </td>
                  <td>{m.state ? `${m.state.battingShort} ${m.state.runs}/${m.state.wickets} (${m.state.overs})` : '—'}</td>
                  <td>
                    <span className={`pill ${m.status === 'live' ? 'live' : ''}`}>{m.status.replace('_', ' ')}</span>
                  </td>
                  <td className="muted">{new Date(m.updated_at).toLocaleString()}</td>
                  <td className="n">
                    <button className="danger" onClick={() => remove(m)}>
                      Delete
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}
