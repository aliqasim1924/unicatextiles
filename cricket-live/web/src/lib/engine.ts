import type {
  BallEvent,
  BatterStats,
  BowlerStats,
  DisplaySettings,
  Highlight,
  InningsState,
  MatchEvent,
  MatchSetup,
  MatchState,
  OverlayState,
  TeamKey,
  Wicket,
} from './types';

export const BALLS_PER_OVER = 6;

export const other = (t: TeamKey): TeamKey => (t === 'A' ? 'B' : 'A');

export function oversText(legalBalls: number): string {
  return `${Math.floor(legalBalls / BALLS_PER_OVER)}.${legalBalls % BALLS_PER_OVER}`;
}

export function playerName(setup: MatchSetup, id: string | null | undefined): string {
  if (!id) return '';
  for (const k of ['A', 'B'] as TeamKey[]) {
    const p = setup.teams[k].players.find((x) => x.id === id);
    if (p) return p.name;
  }
  return id;
}

function newInnings(number: number, batting: TeamKey): InningsState {
  return {
    number,
    batting,
    bowling: other(batting),
    runs: 0,
    wickets: 0,
    legalBalls: 0,
    extras: { wide: 0, noball: 0, bye: 0, legbye: 0 },
    striker: null,
    nonStriker: null,
    bowler: null,
    previousOverBowler: null,
    batters: {},
    battingOrder: [],
    bowlers: {},
    bowlingOrder: [],
    thisOver: [],
    overRunsAgainstBowler: 0,
    overJustCompleted: false,
    partnership: { runs: 0, balls: 0 },
    fallOfWickets: [],
    complete: false,
  };
}

function batter(inn: InningsState, id: string): BatterStats {
  if (!inn.batters[id]) {
    inn.batters[id] = { id, runs: 0, balls: 0, fours: 0, sixes: 0, out: false };
    inn.battingOrder.push(id);
  }
  return inn.batters[id];
}

function bowler(inn: InningsState, id: string): BowlerStats {
  if (!inn.bowlers[id]) {
    inn.bowlers[id] = { id, legalBalls: 0, runs: 0, wickets: 0, maidens: 0, wides: 0, noballs: 0 };
    inn.bowlingOrder.push(id);
  }
  return inn.bowlers[id];
}

export function dismissalText(setup: MatchSetup, w: Wicket, bowlerId: string | null): string {
  const b = playerName(setup, bowlerId);
  const f = playerName(setup, w.fielder);
  switch (w.kind) {
    case 'bowled':
      return `b ${b}`;
    case 'caught':
      return w.fielder && w.fielder === bowlerId ? `c & b ${b}` : `c ${f || 'sub'} b ${b}`;
    case 'lbw':
      return `lbw b ${b}`;
    case 'run_out':
      return f ? `run out (${f})` : 'run out';
    case 'stumped':
      return `st ${f || 'keeper'} b ${b}`;
    case 'hit_wicket':
      return `hit wicket b ${b}`;
    case 'retired_out':
      return 'retired out';
    default:
      return 'out';
  }
}

const bowlerGetsWicket = (w: Wicket) => w.kind !== 'run_out' && w.kind !== 'retired_out' && w.kind !== 'other';

function ballLabel(ev: BallEvent): string {
  let s: string;
  switch (ev.extra) {
    case 'wide':
      s = ev.runs === 0 ? 'wd' : `${ev.runs + 1}wd`;
      break;
    case 'noball':
      s = ev.runs === 0 ? 'nb' : `nb+${ev.runs}`;
      break;
    case 'bye':
      s = `${ev.runs}b`;
      break;
    case 'legbye':
      s = `${ev.runs}lb`;
      break;
    default:
      s = String(ev.runs);
  }
  if (ev.wicket) s = s === '0' ? 'W' : `${s}+W`;
  return s;
}

/** Validates a ball against the current state; returns an error message or null. */
export function validateBall(state: MatchState, ev: BallEvent): string | null {
  const inn = currentInnings(state);
  if (!inn || inn.complete) return 'Innings is not in progress';
  if (state.needs) return `Select ${state.needs === 'openers' ? 'openers and bowler' : 'the new ' + state.needs} first`;
  if (ev.runs < 0 || ev.runs > 7 || !Number.isInteger(ev.runs)) return 'Runs must be 0–7';
  if (ev.wicket) {
    const w = ev.wicket;
    if (w.playerOut !== inn.striker && w.playerOut !== inn.nonStriker) return 'Dismissed player must be at the crease';
    if (w.kind !== 'run_out' && w.kind !== 'retired_out' && w.kind !== 'other' && w.playerOut !== inn.striker)
      return 'Only the striker can be out that way';
    if (ev.extra === 'noball' && !['run_out', 'retired_out', 'other'].includes(w.kind))
      return 'Only run out is possible off a no-ball';
    if (ev.extra === 'wide' && !['run_out', 'stumped', 'hit_wicket', 'retired_out', 'other'].includes(w.kind))
      return 'Only run out / stumped / hit wicket are possible off a wide';
  }
  return null;
}

export function currentInnings(state: MatchState): InningsState | null {
  return state.innings.length ? state.innings[state.innings.length - 1] : null;
}

function applyBall(setup: MatchSetup, state: MatchState, inn: InningsState, ev: BallEvent, index: number) {
  if (inn.overJustCompleted) {
    inn.thisOver = [];
    inn.overJustCompleted = false;
  }
  const striker = batter(inn, inn.striker!);
  const bwl = bowler(inn, inn.bowler!);
  const legal = ev.extra !== 'wide' && ev.extra !== 'noball';

  let total = 0;
  let batRuns = 0;
  let againstBowler = 0;
  switch (ev.extra) {
    case 'wide':
      total = 1 + ev.runs;
      againstBowler = total;
      inn.extras.wide += total;
      bwl.wides += total;
      break;
    case 'noball': {
      total = 1 + ev.runs;
      inn.extras.noball += 1;
      bwl.noballs += 1;
      const kind = ev.nbRunsAre ?? 'bat';
      if (kind === 'bat') {
        batRuns = ev.runs;
        againstBowler = total;
      } else {
        inn.extras[kind] += ev.runs;
        againstBowler = 1;
      }
      break;
    }
    case 'bye':
    case 'legbye':
      total = ev.runs;
      inn.extras[ev.extra] += ev.runs;
      break;
    default:
      total = ev.runs;
      batRuns = ev.runs;
      againstBowler = ev.runs;
  }

  inn.runs += total;
  inn.partnership.runs += total;
  bwl.runs += againstBowler;
  inn.overRunsAgainstBowler += againstBowler;
  striker.runs += batRuns;
  if (batRuns === 4) striker.fours++;
  if (batRuns === 6) striker.sixes++;
  if (ev.extra !== 'wide') {
    striker.balls++;
    inn.partnership.balls++;
  }
  if (legal) {
    inn.legalBalls++;
    bwl.legalBalls++;
  }
  inn.thisOver.push(ballLabel(ev));

  // Runs physically run decide whether the batters crossed.
  const strikerBefore = striker.runs - batRuns;
  if (ev.runs % 2 === 1) swap(inn);

  let highlight: Highlight | null = null;
  if (batRuns === 4) highlight = { id: index, kind: 'four', text: 'FOUR!' };
  if (batRuns === 6) highlight = { id: index, kind: 'six', text: 'SIX!' };
  for (const m of [100, 50]) {
    if (strikerBefore < m && striker.runs >= m) {
      highlight = {
        id: index,
        kind: m === 100 ? 'hundred' : 'fifty',
        text: `${m === 100 ? 'HUNDRED' : 'FIFTY'} for ${playerName(setup, striker.id)}! ${striker.runs} (${striker.balls})`,
      };
      break;
    }
  }

  if (ev.wicket) {
    const w = ev.wicket;
    const out = batter(inn, w.playerOut);
    out.out = true;
    out.howOut = dismissalText(setup, w, inn.bowler);
    if (bowlerGetsWicket(w)) bwl.wickets++;
    inn.wickets++;
    inn.fallOfWickets.push({ score: inn.runs, wicket: inn.wickets, player: w.playerOut, overs: oversText(inn.legalBalls) });
    // Caught: the new batter takes strike (Law 18.11) — i.e. no crossing counts.
    if (w.kind === 'caught' && inn.nonStriker === w.playerOut) swap(inn);
    if (inn.striker === w.playerOut) inn.striker = null;
    else if (inn.nonStriker === w.playerOut) inn.nonStriker = null;
    inn.partnership = { runs: 0, balls: 0 };
    highlight = {
      id: index,
      kind: 'wicket',
      text: `WICKET! ${playerName(setup, out.id)} ${out.howOut} ${out.runs} (${out.balls})`,
    };
  }

  const overDone = legal && inn.legalBalls % BALLS_PER_OVER === 0;
  if (overDone) {
    if (inn.overRunsAgainstBowler === 0) bwl.maidens++;
    inn.overRunsAgainstBowler = 0;
    inn.overJustCompleted = true;
    inn.previousOverBowler = inn.bowler;
    inn.bowler = null;
    swap(inn);
  }

  state.highlight = highlight ?? state.highlight;
  checkInningsEnd(setup, state, inn, index);
}

function swap(inn: InningsState) {
  const s = inn.striker;
  inn.striker = inn.nonStriker;
  inn.nonStriker = s;
}

function checkInningsEnd(setup: MatchSetup, state: MatchState, inn: InningsState, index: number) {
  let reason: string | null = null;
  if (inn.wickets >= setup.playersPerSide - 1) reason = 'All out';
  else if (inn.legalBalls >= setup.oversPerInnings * BALLS_PER_OVER) reason = 'Overs complete';
  else if (state.target != null && inn.runs >= state.target) reason = 'Target reached';
  if (reason) endInnings(setup, state, inn, reason, index);
}

function endInnings(setup: MatchSetup, state: MatchState, inn: InningsState, reason: string, index: number) {
  inn.complete = true;
  inn.endReason = reason;
  if (inn.number === 1) {
    state.target = inn.runs + 1;
    state.status = 'innings_break';
    const t = setup.teams[inn.batting];
    state.highlight = {
      id: index,
      kind: 'innings_end',
      text: `End of innings: ${t.short} ${inn.runs}/${inn.wickets}. Target ${state.target}`,
    };
  } else {
    state.status = 'completed';
    state.result = resultText(setup, state, inn);
    state.highlight = { id: index, kind: 'result', text: state.result };
  }
}

function resultText(setup: MatchSetup, state: MatchState, inn: InningsState): string {
  const chasing = setup.teams[inn.batting];
  const defending = setup.teams[inn.bowling];
  const target = state.target!;
  if (inn.runs >= target) {
    const wkts = setup.playersPerSide - 1 - inn.wickets;
    const ballsLeft = setup.oversPerInnings * BALLS_PER_OVER - inn.legalBalls;
    return `${chasing.name} won by ${wkts} wicket${wkts === 1 ? '' : 's'}${ballsLeft > 0 ? ` (${ballsLeft} ball${ballsLeft === 1 ? '' : 's'} left)` : ''}`;
  }
  if (inn.runs === target - 1) return 'Match tied';
  const margin = target - 1 - inn.runs;
  return `${defending.name} won by ${margin} run${margin === 1 ? '' : 's'}`;
}

function computeNeeds(state: MatchState): MatchState['needs'] {
  const inn = currentInnings(state);
  if (!inn) return state.status === 'completed' ? null : 'openers';
  if (inn.complete) return state.status === 'innings_break' ? 'openers' : null;
  if (!inn.striker || !inn.nonStriker) return 'batter';
  if (!inn.bowler) return 'bowler';
  return null;
}

/** Replays the full event log into a match state. Pure and deterministic. */
export function computeState(setup: MatchSetup, events: MatchEvent[]): MatchState {
  const state: MatchState = {
    status: 'setup',
    innings: [],
    target: null,
    result: null,
    needs: 'openers',
    highlight: null,
    eventCount: events.length,
  };

  events.forEach((ev, index) => {
    const inn = currentInnings(state);
    switch (ev.t) {
      case 'start_innings': {
        if (state.innings.length >= 2 || (inn && !inn.complete)) return;
        const batting = inn ? inn.bowling : setup.battingFirst;
        const ni = newInnings(state.innings.length + 1, batting);
        ni.striker = ev.striker;
        ni.nonStriker = ev.nonStriker;
        ni.bowler = ev.bowler;
        batter(ni, ev.striker);
        batter(ni, ev.nonStriker);
        bowler(ni, ev.bowler);
        state.innings.push(ni);
        state.status = 'live';
        break;
      }
      case 'ball':
        if (inn && !inn.complete && inn.striker && inn.nonStriker && inn.bowler) applyBall(setup, state, inn, ev, index);
        break;
      case 'new_batter':
        if (!inn || inn.complete) return;
        batter(inn, ev.player);
        if (!inn.striker) inn.striker = ev.player;
        else if (!inn.nonStriker) inn.nonStriker = ev.player;
        break;
      case 'new_bowler':
        if (!inn || inn.complete) return;
        bowler(inn, ev.player);
        inn.bowler = ev.player;
        break;
      case 'swap_strike':
        if (inn && !inn.complete) swap(inn);
        break;
      case 'end_innings':
        if (inn && !inn.complete) endInnings(setup, state, inn, ev.reason ?? 'Innings closed', index);
        break;
    }
  });

  state.needs = computeNeeds(state);
  return state;
}

export function figures(b: BowlerStats): string {
  return `${b.wickets}-${b.runs}`;
}

export function rate(runs: number, balls: number): string {
  return balls === 0 ? '0.00' : ((runs * BALLS_PER_OVER) / balls).toFixed(2);
}

export function buildOverlay(
  title: string,
  setup: MatchSetup,
  state: MatchState,
  display: DisplaySettings,
): OverlayState {
  const inn = currentInnings(state);
  const battingKey = inn?.batting ?? setup.battingFirst;
  const bat = setup.teams[battingKey];
  const bowl = setup.teams[other(battingKey)];
  const first = state.innings[0];
  const second = state.innings[1];
  const maxBalls = setup.oversPerInnings * BALLS_PER_OVER;

  let equation: string | null = null;
  let rrr: string | null = null;
  if (second && state.target != null && !second.complete) {
    const need = state.target - second.runs;
    const left = maxBalls - second.legalBalls;
    equation = `Need ${need} run${need === 1 ? '' : 's'} off ${left} ball${left === 1 ? '' : 's'}`;
    rrr = left > 0 ? rate(need, left) : null;
  } else if (state.status === 'innings_break' && state.target != null) {
    equation = `${bowl.name} need ${state.target} to win`;
  }

  // During the innings break, show the next batting side's target but keep the scorecard of innings 1.
  const showBatter = (id: string | null) => {
    if (!inn || !id || inn.complete) return null;
    const b = inn.batters[id];
    return b ? { name: playerName(setup, id), runs: b.runs, balls: b.balls } : null;
  };
  const bowlerId = inn && !inn.complete ? inn.bowler ?? inn.previousOverBowler : null;
  const bs = bowlerId && inn ? inn.bowlers[bowlerId] : null;

  return {
    v: 1,
    title,
    status: state.status,
    showOverlay: display.showOverlay,
    banner: display.banner,
    battingShort: bat.short,
    battingName: bat.name,
    battingColor: bat.color,
    bowlingShort: bowl.short,
    bowlingName: bowl.name,
    bowlingColor: bowl.color,
    innings: inn?.number ?? 0,
    runs: inn?.runs ?? 0,
    wickets: inn?.wickets ?? 0,
    overs: oversText(inn?.legalBalls ?? 0),
    oversLimit: setup.oversPerInnings,
    crr: rate(inn?.runs ?? 0, inn?.legalBalls ?? 0),
    target: state.target,
    equation,
    rrr,
    firstInnings: second || state.status === 'innings_break'
      ? `${setup.teams[first.batting].short} ${first.runs}/${first.wickets} (${oversText(first.legalBalls)})`
      : null,
    striker: showBatter(inn?.striker ?? null),
    nonStriker: showBatter(inn?.nonStriker ?? null),
    bowler: bs ? { name: playerName(setup, bs.id), figures: figures(bs), overs: oversText(bs.legalBalls) } : null,
    thisOver: display.showThisOver && inn ? inn.thisOver : [],
    partnership: inn && !inn.complete ? `${inn.partnership.runs} (${inn.partnership.balls})` : null,
    highlight: state.highlight,
    result: state.result,
    updatedAt: new Date().toISOString(),
  };
}
