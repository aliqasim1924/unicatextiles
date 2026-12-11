import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { appendEvent, deleteEvent, loadMatch, publish, type MatchRow } from '../lib/api';
import { buildOverlay, computeState, currentInnings, oversText, other, playerName, rate, validateBall } from '../lib/engine';
import {
  defaultDisplay,
  type BallEvent,
  type DisplaySettings,
  type ExtraType,
  type MatchEvent,
  type MatchSetup,
  type MatchState,
  type TeamKey,
  type WicketKind,
} from '../lib/types';
import { ScoreBar } from '../components/ScoreBar';
import { go } from '../App';

type Sync = { kind: 'ok' | 'saving' | 'err'; msg?: string };

export function Scorer({ id }: { id: string }) {
  const [match, setMatch] = useState<MatchRow | null>(null);
  const [events, setEvents] = useState<MatchEvent[]>([]);
  const [setup, setSetup] = useState<MatchSetup | null>(null);
  const [display, setDisplay] = useState<DisplaySettings>(defaultDisplay);
  const [loadErr, setLoadErr] = useState<string | null>(null);
  const [sync, setSync] = useState<Sync>({ kind: 'ok' });
  const [notice, setNotice] = useState<string | null>(null);
  const [extra, setExtra] = useState<ExtraType | null>(null);
  const [nbRunsAre, setNbRunsAre] = useState<'bat' | 'bye' | 'legbye'>('bat');
  const [wicketOpen, setWicketOpen] = useState(false);

  // Refs so queued network writes always see the latest values.
  const eventsRef = useRef<MatchEvent[]>([]);
  const setupRef = useRef<MatchSetup | null>(null);
  const displayRef = useRef<DisplaySettings>(defaultDisplay);
  const queue = useRef<Promise<void>>(Promise.resolve());
  const pending = useRef(0);

  const reload = useCallback(async () => {
    try {
      const { match, events } = await loadMatch(id);
      setMatch(match);
      eventsRef.current = events;
      setEvents(events);
      setupRef.current = match.setup;
      setSetup(match.setup);
      const d = { ...defaultDisplay, ...match.display };
      displayRef.current = d;
      setDisplay(d);
    } catch (e) {
      setLoadErr((e as Error).message);
    }
  }, [id]);

  useEffect(() => {
    reload();
  }, [reload]);

  const state: MatchState | null = useMemo(() => (setup ? computeState(setup, events) : null), [setup, events]);

  /** Serialises writes so balls always reach the database in order. */
  const enqueue = useCallback(
    (fn: () => Promise<void>) => {
      pending.current++;
      setSync({ kind: 'saving' });
      queue.current = queue.current
        .then(fn)
        .then(() => {
          pending.current--;
          if (pending.current === 0) setSync({ kind: 'ok' });
        })
        .catch(async (e: Error) => {
          pending.current = 0;
          setSync({ kind: 'err', msg: e.message });
          await reload(); // fall back to whatever the database has
        });
    },
    [reload],
  );

  const pushState = useCallback(
    async (evs: MatchEvent[], fresh: boolean) => {
      const su = setupRef.current!;
      const st = computeState(su, evs);
      const overlay = buildOverlay(match?.title ?? '', su, st, displayRef.current);
      // Only the write caused by the event that produced a highlight carries it, with a time-based id,
      // so the phone pops it up exactly once (and never again after an undo).
      overlay.highlight =
        fresh && st.highlight && st.highlight.id === evs.length - 1 ? { ...st.highlight, id: Date.now() } : null;
      await publish(id, { state: overlay, status: st.status });
    },
    [id, match?.title],
  );

  const record = useCallback(
    (ev: MatchEvent) => {
      const su = setupRef.current;
      if (!su) return;
      if (ev.t === 'ball') {
        const err = validateBall(computeState(su, eventsRef.current), ev);
        if (err) {
          setNotice(err);
          return;
        }
      }
      setNotice(null);
      const next = [...eventsRef.current, ev];
      eventsRef.current = next;
      setEvents(next);
      const seq = next.length;
      enqueue(async () => {
        await appendEvent(id, seq, ev);
        await pushState(next, true);
      });
    },
    [enqueue, id, pushState],
  );

  const undo = useCallback(() => {
    const cur = eventsRef.current;
    if (!cur.length) return;
    const seq = cur.length;
    const next = cur.slice(0, -1);
    eventsRef.current = next;
    setEvents(next);
    setNotice(null);
    enqueue(async () => {
      await deleteEvent(id, seq);
      await pushState(next, false);
    });
  }, [enqueue, id, pushState]);

  const updateDisplay = (patch: Partial<DisplaySettings>) => {
    const d = { ...displayRef.current, ...patch };
    displayRef.current = d;
    setDisplay(d);
    enqueue(async () => {
      await publish(id, { display: d });
      await pushState(eventsRef.current, false);
    });
  };

  const addPlayer = (team: TeamKey, name: string): string => {
    const su = setupRef.current!;
    const pid = `${team}${Date.now().toString(36)}`;
    const next: MatchSetup = {
      ...su,
      teams: { ...su.teams, [team]: { ...su.teams[team], players: [...su.teams[team].players, { id: pid, name }] } },
    };
    setupRef.current = next;
    setSetup(next);
    enqueue(() => publish(id, { setup: next }));
    return pid;
  };

  const ball = useCallback(
    (runs: number) => {
      const ev: BallEvent = { t: 'ball', runs };
      if (extra) ev.extra = extra;
      if (extra === 'noball' && nbRunsAre !== 'bat') ev.nbRunsAre = nbRunsAre;
      record(ev);
      setExtra(null);
      setNbRunsAre('bat');
    },
    [extra, nbRunsAre, record],
  );

  // Keyboard shortcuts for fast scoring.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const tag = (e.target as HTMLElement).tagName;
      if (wicketOpen || ['INPUT', 'SELECT', 'TEXTAREA'].includes(tag) || e.metaKey || e.ctrlKey) return;
      const k = e.key.toLowerCase();
      if (k === 'u' || k === 'backspace') {
        e.preventDefault();
        undo();
        return;
      }
      if (state?.needs) return; // finish choosing the batter/bowler first
      if (/^[0-6]$/.test(k)) ball(+k);
      else if (k === 'w') setExtra((x) => (x === 'wide' ? null : 'wide'));
      else if (k === 'n') setExtra((x) => (x === 'noball' ? null : 'noball'));
      else if (k === 'b') setExtra((x) => (x === 'bye' ? null : 'bye'));
      else if (k === 'l') setExtra((x) => (x === 'legbye' ? null : 'legbye'));
      else if (k === 'x') setWicketOpen(true);
      else if (k === 's') record({ t: 'swap_strike' });
      else return;
      e.preventDefault();
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  }, [ball, record, undo, state?.needs, wicketOpen]);

  if (loadErr) return <div className="page error">{loadErr}</div>;
  if (!match || !setup || !state) return <div className="page muted">Loading match…</div>;

  const inn = currentInnings(state);
  const overlay = buildOverlay(match.title, setup, state, display);
  const nextBatting: TeamKey = inn ? other(inn.batting) : setup.battingFirst;
  const overlayUrl = `${window.location.origin}${window.location.pathname}#/overlay/${id}`;

  return (
    <div className="page">
      <div className="topbar">
        <div className="row">
          <button onClick={() => go('/')}>←</button>
          <h1>{match.title}</h1>
          <span className={`pill ${state.status === 'live' ? 'live' : ''}`}>{state.status.replace('_', ' ')}</span>
        </div>
        <span className={`sync ${sync.kind === 'err' ? 'err' : sync.kind === 'ok' ? 'ok' : ''}`}>
          {sync.kind === 'ok' ? '● Synced to phone' : sync.kind === 'saving' ? '◌ Saving…' : `✕ ${sync.msg} — reloaded`}
        </span>
      </div>

      <div className="scorer">
        <div className="stack">
          <ScoreBar s={overlay} />
          <div className="card">
            {inn ? (
              <div className="row" style={{ justifyContent: 'space-between' }}>
                <div>
                  <div className="muted">
                    {setup.teams[inn.batting].name} — innings {inn.number}
                  </div>
                  <div className="bigscore">
                    {inn.runs}/{inn.wickets} <span style={{ fontSize: 24 }}>({oversText(inn.legalBalls)} / {setup.oversPerInnings})</span>
                  </div>
                </div>
                <div className="muted" style={{ textAlign: 'right' }}>
                  CRR {rate(inn.runs, inn.legalBalls)}
                  {overlay.equation && <div style={{ color: '#fde68a' }}>{overlay.equation}</div>}
                  {state.result && <div style={{ color: '#5eead4', fontWeight: 700 }}>{state.result}</div>}
                </div>
              </div>
            ) : (
              <span className="muted">{setup.tossText ?? 'Match not started.'}</span>
            )}
          </div>

          {state.needs && state.status !== 'completed' && (
            <NeedsPanel key={`${state.needs}-${state.eventCount}`} state={state} setup={setup} nextBatting={nextBatting} onRecord={record} onAddPlayer={addPlayer} />
          )}

          {inn && !inn.complete && (
            <div className="card stack">
              <div className="extras">
                {(
                  [
                    ['wide', 'Wide', 'W'],
                    ['noball', 'No ball', 'N'],
                    ['bye', 'Bye', 'B'],
                    ['legbye', 'Leg bye', 'L'],
                  ] as [ExtraType, string, string][]
                ).map(([k, label, key]) => (
                  <button key={k} className={extra === k ? 'on' : ''} disabled={!!state.needs} onClick={() => setExtra(extra === k ? null : k)}>
                    {label}
                    <span className="kbd">{key}</span>
                  </button>
                ))}
              </div>
              {extra === 'noball' && (
                <div className="row">
                  <span className="muted">Runs on the no-ball were:</span>
                  {(['bat', 'bye', 'legbye'] as const).map((k) => (
                    <button key={k} className={nbRunsAre === k ? 'on' : ''} onClick={() => setNbRunsAre(k)}>
                      {k === 'bat' ? 'Off the bat' : k === 'bye' ? 'Byes' : 'Leg byes'}
                    </button>
                  ))}
                </div>
              )}
              {extra && (
                <div className="muted" style={{ fontSize: 13 }}>
                  {extra === 'wide' && 'Press the runs taken on top of the wide (0 = just the wide, 4 = wide to the boundary).'}
                  {extra === 'noball' && 'Press the runs scored on top of the 1-run no-ball penalty.'}
                  {(extra === 'bye' || extra === 'legbye') && 'Press the number of byes run.'}
                </div>
              )}
              <div className="pad">
                {[0, 1, 2, 3, 4, 6, 5].map((r) => (
                  <button key={r} className={r === 4 ? 'b4' : r === 6 ? 'b6' : ''} disabled={!!state.needs} onClick={() => ball(r)}>
                    {r === 0 ? '•' : r}
                    <span className="kbd">{r}</span>
                  </button>
                ))}
                <button className="wkt" disabled={!!state.needs} onClick={() => setWicketOpen(true)}>
                  W<span className="kbd">X</span>
                </button>
              </div>
              <div className="row">
                <button onClick={undo} disabled={!events.length}>
                  ↶ Undo <span className="kbd">U</span>
                </button>
                <button onClick={() => record({ t: 'swap_strike' })}>
                  ⇄ Swap strike <span className="kbd">S</span>
                </button>
                <button
                  className="danger"
                  onClick={() => confirm('End this innings now?') && record({ t: 'end_innings', reason: 'Innings closed' })}
                >
                  End innings
                </button>
              </div>
              {notice && <div className="error">{notice}</div>}
            </div>
          )}
          {(!inn || inn.complete) && events.length > 0 && (
            <button onClick={undo}>↶ Undo last action</button>
          )}

          <DisplayPanel display={display} onChange={updateDisplay} />
        </div>

        <div className="stack">
          {inn && <Scorecard setup={setup} state={state} />}
          <div className="card stack">
            <h3 style={{ margin: 0 }}>Connect the camera</h3>
            <ol className="muted" style={{ margin: 0, paddingLeft: 18, lineHeight: 1.6 }}>
              <li>Open <b>CricketCam</b> on the iPhone → <b>Match</b>.</li>
              <li>Pick <b>{match.title}</b> from the list (or paste this ID): <code className="id">{id}</code></li>
              <li>The scorebar appears on the phone and in the YouTube stream within a second of each ball.</li>
            </ol>
            <div className="muted" style={{ fontSize: 13 }}>
              Streaming from OBS/vMix instead? Add a 1920×1080 Browser Source:{' '}
              <a href={overlayUrl} target="_blank" rel="noreferrer">
                {overlayUrl}
              </a>
            </div>
          </div>
        </div>
      </div>

      {wicketOpen && inn && (
        <WicketModal
          setup={setup}
          state={state}
          extra={extra}
          onClose={() => setWicketOpen(false)}
          onSubmit={(ev) => {
            setWicketOpen(false);
            record(ev);
            setExtra(null);
          }}
        />
      )}
    </div>
  );
}

function PlayerSelect({
  label,
  team,
  setup,
  exclude,
  value,
  onChange,
  onAddPlayer,
  describe,
}: {
  label: string;
  team: TeamKey;
  setup: MatchSetup;
  exclude: (string | null | undefined)[];
  value: string;
  onChange: (id: string) => void;
  onAddPlayer: (team: TeamKey, name: string) => string;
  describe?: (id: string) => string;
}) {
  const [adding, setAdding] = useState(false);
  const [name, setName] = useState('');
  const options = setup.teams[team].players.filter((p) => !exclude.includes(p.id) || p.id === value);
  return (
    <div>
      <label>{label}</label>
      {adding ? (
        <div className="row" style={{ flexWrap: 'nowrap' }}>
          <input
            autoFocus
            placeholder={`New ${setup.teams[team].short} player`}
            value={name}
            onChange={(e) => setName(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && name.trim()) {
                onChange(onAddPlayer(team, name.trim()));
                setAdding(false);
                setName('');
              }
            }}
          />
          <button
            disabled={!name.trim()}
            onClick={() => {
              onChange(onAddPlayer(team, name.trim()));
              setAdding(false);
              setName('');
            }}
          >
            Add
          </button>
          <button onClick={() => setAdding(false)}>✕</button>
        </div>
      ) : (
        <select
          value={value}
          onChange={(e) => (e.target.value === '__add' ? setAdding(true) : onChange(e.target.value))}
        >
          <option value="">— select —</option>
          {options.map((p) => (
            <option key={p.id} value={p.id}>
              {p.name}
              {describe ? describe(p.id) : ''}
            </option>
          ))}
          <option value="__add">+ Add new player…</option>
        </select>
      )}
    </div>
  );
}

function NeedsPanel({
  state,
  setup,
  nextBatting,
  onRecord,
  onAddPlayer,
}: {
  state: MatchState;
  setup: MatchSetup;
  nextBatting: TeamKey;
  onRecord: (e: MatchEvent) => void;
  onAddPlayer: (team: TeamKey, name: string) => string;
}) {
  const inn = currentInnings(state);
  const [a, setA] = useState('');
  const [b, setB] = useState('');
  const [c, setC] = useState('');

  if (state.needs === 'openers') {
    const batting = inn && inn.complete ? other(inn.batting) : nextBatting;
    const bowling = other(batting);
    return (
      <div className="card stack" style={{ borderColor: '#f59e0b' }}>
        <h3 style={{ margin: 0 }}>
          Start innings {state.innings.length + 1}: {setup.teams[batting].name} batting
        </h3>
        <div className="grid3">
          <PlayerSelect label="Striker" team={batting} setup={setup} exclude={[b]} value={a} onChange={setA} onAddPlayer={onAddPlayer} />
          <PlayerSelect label="Non-striker" team={batting} setup={setup} exclude={[a]} value={b} onChange={setB} onAddPlayer={onAddPlayer} />
          <PlayerSelect label="Opening bowler" team={bowling} setup={setup} exclude={[]} value={c} onChange={setC} onAddPlayer={onAddPlayer} />
        </div>
        <button
          className="primary"
          disabled={!a || !b || !c || a === b}
          onClick={() => onRecord({ t: 'start_innings', striker: a, nonStriker: b, bowler: c })}
        >
          Start innings
        </button>
      </div>
    );
  }
  if (!inn) return null;

  if (state.needs === 'batter') {
    const batted = inn.battingOrder;
    return (
      <div className="card stack" style={{ borderColor: '#f59e0b' }}>
        <h3 style={{ margin: 0 }}>New batter</h3>
        <PlayerSelect label="Who's in next?" team={inn.batting} setup={setup} exclude={batted} value={a} onChange={setA} onAddPlayer={onAddPlayer} />
        <button className="primary" disabled={!a} onClick={() => onRecord({ t: 'new_batter', player: a })}>
          Send in {playerName(setup, a) || 'batter'}
        </button>
      </div>
    );
  }

  // needs bowler
  return (
    <div className="card stack" style={{ borderColor: '#f59e0b' }}>
      <h3 style={{ margin: 0 }}>Over {Math.floor(inn.legalBalls / 6) + 1}: next bowler</h3>
      <PlayerSelect
        label={inn.previousOverBowler ? `Can't be ${playerName(setup, inn.previousOverBowler)} (bowled the last over)` : 'Bowler'}
        team={inn.bowling}
        setup={setup}
        exclude={[inn.previousOverBowler]}
        value={a}
        onChange={setA}
        onAddPlayer={onAddPlayer}
        describe={(pid) => {
          const s = inn.bowlers[pid];
          return s ? `  —  ${oversText(s.legalBalls)} ov, ${s.wickets}-${s.runs}` : '';
        }}
      />
      <button className="primary" disabled={!a} onClick={() => onRecord({ t: 'new_bowler', player: a })}>
        {playerName(setup, a) || 'Bowler'} to bowl
      </button>
    </div>
  );
}

const WICKET_KINDS: [WicketKind, string][] = [
  ['bowled', 'Bowled'],
  ['caught', 'Caught'],
  ['lbw', 'LBW'],
  ['run_out', 'Run out'],
  ['stumped', 'Stumped'],
  ['hit_wicket', 'Hit wicket'],
  ['retired_out', 'Retired out'],
  ['other', 'Other'],
];

function WicketModal({
  setup,
  state,
  extra,
  onClose,
  onSubmit,
}: {
  setup: MatchSetup;
  state: MatchState;
  extra: ExtraType | null;
  onClose: () => void;
  onSubmit: (e: BallEvent) => void;
}) {
  const inn = currentInnings(state)!;
  const [kind, setKind] = useState<WicketKind>('bowled');
  const [out, setOut] = useState(inn.striker ?? '');
  const [fielder, setFielder] = useState('');
  const [runs, setRuns] = useState(0);
  const strikerOnly = !['run_out', 'retired_out', 'other'].includes(kind);
  const needsFielder = kind === 'caught' || kind === 'run_out' || kind === 'stumped';
  const ev: BallEvent = {
    t: 'ball',
    runs: kind === 'run_out' || kind === 'other' ? runs : 0,
    ...(extra ? { extra } : {}),
    wicket: { kind, playerOut: strikerOnly ? inn.striker! : out, ...(fielder ? { fielder } : {}) },
  };
  const err = validateBall(state, ev);

  return (
    <div className="modal-bg" onClick={onClose}>
      <div className="card modal stack" onClick={(e) => e.stopPropagation()}>
        <h3 style={{ margin: 0 }}>Wicket{extra ? ` (on a ${extra})` : ''}</h3>
        <div className="row">
          {WICKET_KINDS.map(([k, l]) => (
            <button key={k} className={kind === k ? 'on' : ''} onClick={() => setKind(k)}>
              {l}
            </button>
          ))}
        </div>
        {!strikerOnly && (
          <div>
            <label>Who is out?</label>
            <select value={out} onChange={(e) => setOut(e.target.value)}>
              {[inn.striker, inn.nonStriker].map((pid) => (
                <option key={pid!} value={pid!}>
                  {playerName(setup, pid)} {pid === inn.striker ? '(striker)' : '(non-striker)'}
                </option>
              ))}
            </select>
          </div>
        )}
        {needsFielder && (
          <div>
            <label>{kind === 'stumped' ? 'Wicket-keeper' : 'Fielder'} (optional)</label>
            <select value={fielder} onChange={(e) => setFielder(e.target.value)}>
              <option value="">—</option>
              {setup.teams[inn.bowling].players.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.name}
                  {p.id === inn.bowler ? ' (bowler)' : ''}
                </option>
              ))}
            </select>
          </div>
        )}
        {(kind === 'run_out' || kind === 'other') && (
          <div>
            <label>Runs completed before the wicket</label>
            <div className="row">
              {[0, 1, 2, 3].map((r) => (
                <button key={r} className={runs === r ? 'on' : ''} onClick={() => setRuns(r)}>
                  {r}
                </button>
              ))}
            </div>
          </div>
        )}
        {err && <div className="error">{err}</div>}
        <div className="row" style={{ justifyContent: 'flex-end' }}>
          <button onClick={onClose}>Cancel</button>
          <button className="primary" disabled={!!err} onClick={() => onSubmit(ev)}>
            Confirm wicket
          </button>
        </div>
      </div>
    </div>
  );
}

function DisplayPanel({ display, onChange }: { display: DisplaySettings; onChange: (p: Partial<DisplaySettings>) => void }) {
  const [text, setText] = useState(display.banner ?? '');
  const presets = ['Drinks break', 'Rain delay', 'Strategic timeout', 'Innings break', 'Review in progress', 'Match starting soon'];
  return (
    <div className="card stack">
      <h3 style={{ margin: 0 }}>On-screen graphics</h3>
      <div className="row">
        <button className={display.showOverlay ? 'on' : ''} onClick={() => onChange({ showOverlay: !display.showOverlay })}>
          {display.showOverlay ? 'Scorebar ON' : 'Scorebar OFF'}
        </button>
        <button className={display.showThisOver ? 'on' : ''} onClick={() => onChange({ showThisOver: !display.showThisOver })}>
          This-over balls {display.showThisOver ? 'ON' : 'OFF'}
        </button>
      </div>
      <div className="row" style={{ flexWrap: 'nowrap' }}>
        <input placeholder="Banner message shown above the scorebar" value={text} onChange={(e) => setText(e.target.value)} />
        <button onClick={() => onChange({ banner: text.trim() || null })}>Show</button>
        <button onClick={() => { setText(''); onChange({ banner: null }); }} disabled={!display.banner}>
          Clear
        </button>
      </div>
      <div className="row">
        {presets.map((p) => (
          <button key={p} style={{ fontSize: 13 }} onClick={() => { setText(p); onChange({ banner: p }); }}>
            {p}
          </button>
        ))}
      </div>
    </div>
  );
}

function Scorecard({ setup, state }: { setup: MatchSetup; state: MatchState }) {
  const [shown, setShown] = useState<number | null>(null);
  const idx = shown ?? state.innings.length - 1;
  const inn = state.innings[idx];
  if (!inn) return null;
  const extras = inn.extras.wide + inn.extras.noball + inn.extras.bye + inn.extras.legbye;
  return (
    <div className="card stack">
      <div className="row" style={{ justifyContent: 'space-between' }}>
        <h3 style={{ margin: 0 }}>
          {setup.teams[inn.batting].name} {inn.runs}/{inn.wickets} ({oversText(inn.legalBalls)})
        </h3>
        {state.innings.length > 1 && (
          <div className="row">
            {state.innings.map((i, n) => (
              <button key={n} className={n === idx ? 'on' : ''} onClick={() => setShown(n)}>
                {setup.teams[i.batting].short}
              </button>
            ))}
          </div>
        )}
      </div>
      <table>
        <thead>
          <tr>
            <th>Batter</th>
            <th />
            <th className="n">R</th>
            <th className="n">B</th>
            <th className="n">4s</th>
            <th className="n">6s</th>
            <th className="n">SR</th>
          </tr>
        </thead>
        <tbody>
          {inn.battingOrder.map((pid) => {
            const b = inn.batters[pid];
            return (
              <tr key={pid} className={pid === inn.striker && !inn.complete ? 'striker' : ''}>
                <td>
                  {playerName(setup, pid)}
                  {pid === inn.striker && !inn.complete ? ' *' : ''}
                </td>
                <td className="muted" style={{ fontSize: 12 }}>
                  {b.out ? b.howOut : 'not out'}
                </td>
                <td className="n">{b.runs}</td>
                <td className="n">{b.balls}</td>
                <td className="n">{b.fours}</td>
                <td className="n">{b.sixes}</td>
                <td className="n">{b.balls ? ((b.runs * 100) / b.balls).toFixed(1) : '-'}</td>
              </tr>
            );
          })}
          <tr>
            <td colSpan={2} className="muted">
              Extras (wd {inn.extras.wide}, nb {inn.extras.noball}, b {inn.extras.bye}, lb {inn.extras.legbye})
            </td>
            <td className="n">{extras}</td>
            <td colSpan={4} />
          </tr>
        </tbody>
      </table>
      <table>
        <thead>
          <tr>
            <th>Bowler</th>
            <th className="n">O</th>
            <th className="n">M</th>
            <th className="n">R</th>
            <th className="n">W</th>
            <th className="n">Econ</th>
          </tr>
        </thead>
        <tbody>
          {inn.bowlingOrder.map((pid) => {
            const b = inn.bowlers[pid];
            return (
              <tr key={pid} className={pid === inn.bowler && !inn.complete ? 'striker' : ''}>
                <td>{playerName(setup, pid)}</td>
                <td className="n">{oversText(b.legalBalls)}</td>
                <td className="n">{b.maidens}</td>
                <td className="n">{b.runs}</td>
                <td className="n">{b.wickets}</td>
                <td className="n">{rate(b.runs, b.legalBalls)}</td>
              </tr>
            );
          })}
        </tbody>
      </table>
      {inn.fallOfWickets.length > 0 && (
        <div className="muted" style={{ fontSize: 13 }}>
          FoW:{' '}
          {inn.fallOfWickets.map((f) => `${f.score}-${f.wicket} (${playerName(setup, f.player)}, ${f.overs})`).join(', ')}
        </div>
      )}
    </div>
  );
}
