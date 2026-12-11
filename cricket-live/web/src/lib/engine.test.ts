import { describe, expect, it } from 'vitest';
import { buildOverlay, computeState, currentInnings, validateBall } from './engine';
import { defaultDisplay, type BallEvent, type MatchEvent, type MatchSetup } from './types';

const players = (p: string) => Array.from({ length: 11 }, (_, i) => ({ id: `${p}${i + 1}`, name: `${p} Player ${i + 1}` }));

const setup: MatchSetup = {
  teams: {
    A: { name: 'Lions', short: 'LIO', color: '#0f766e', players: players('a') },
    B: { name: 'Tigers', short: 'TIG', color: '#b91c1c', players: players('b') },
  },
  oversPerInnings: 2,
  playersPerSide: 11,
  battingFirst: 'A',
};

const start: MatchEvent = { t: 'start_innings', striker: 'a1', nonStriker: 'a2', bowler: 'b1' };
const ball = (runs: number, extra?: BallEvent['extra'], more: Partial<BallEvent> = {}): BallEvent => ({ t: 'ball', runs, extra, ...more });

describe('engine', () => {
  it('scores runs, rotates strike on odd runs and at over end', () => {
    const s = computeState(setup, [start, ball(1), ball(4), ball(0), ball(2), ball(6), ball(3)]);
    const inn = currentInnings(s)!;
    expect(inn.runs).toBe(16);
    expect(inn.legalBalls).toBe(6);
    expect(inn.batters.a1.runs).toBe(1);
    expect(inn.batters.a2).toMatchObject({ runs: 15, balls: 5, fours: 1, sixes: 1 });
    // a2 hit 3 off the last ball (crossed → a1 on strike), then end of over swaps back to a2.
    expect(inn.striker).toBe('a2');
    expect(inn.bowler).toBeNull();
    expect(s.needs).toBe('bowler');
    expect(inn.bowlers.b1).toMatchObject({ legalBalls: 6, runs: 16, maidens: 0 });
  });

  it('handles wides, no-balls, byes and leg byes', () => {
    const s = computeState(setup, [
      start,
      ball(0, 'wide'),
      ball(4, 'wide'),
      ball(1, 'noball'),
      ball(2, 'noball', { nbRunsAre: 'legbye' }),
      ball(1, 'bye'),
      ball(4, 'legbye'),
    ]);
    const inn = currentInnings(s)!;
    expect(inn.runs).toBe(1 + 5 + 2 + 3 + 1 + 4);
    expect(inn.legalBalls).toBe(2);
    expect(inn.extras).toEqual({ wide: 6, noball: 2, bye: 1, legbye: 6 });
    expect(inn.bowlers.b1.runs).toBe(1 + 5 + 2 + 1); // byes/leg byes not charged
    expect(inn.batters.a1.balls + inn.batters.a2.balls).toBe(4); // no-balls count as faced, wides don't
    expect(inn.thisOver).toEqual(['wd', '5wd', 'nb+1', 'nb+2', '1b', '4lb']);
  });

  it('requires a new batter after a wicket; caught brings the new batter on strike', () => {
    let ev: MatchEvent[] = [start, ball(0, undefined, { wicket: { kind: 'caught', playerOut: 'a1', fielder: 'b5' } })];
    let s = computeState(setup, ev);
    expect(s.needs).toBe('batter');
    expect(s.highlight?.kind).toBe('wicket');
    expect(currentInnings(s)!.batters.a1.howOut).toBe('c b Player 5 b b Player 1');
    ev = [...ev, { t: 'new_batter', player: 'a3' }];
    s = computeState(setup, ev);
    expect(currentInnings(s)!.striker).toBe('a3');
    expect(s.needs).toBeNull();
  });

  it('run out of the non-striker after a single', () => {
    const s = computeState(setup, [start, ball(1, undefined, { wicket: { kind: 'run_out', playerOut: 'a1' } }), { t: 'new_batter', player: 'a3' }]);
    const inn = currentInnings(s)!;
    // a1 took a single and crossed to non-striker end, got run out there.
    expect(inn.runs).toBe(1);
    expect(inn.striker).toBe('a2');
    expect(inn.nonStriker).toBe('a3');
    expect(inn.bowlers.b1.wickets).toBe(0);
  });

  it('records a maiden and blocks scoring until a new bowler is chosen', () => {
    const s = computeState(setup, [start, ...Array.from({ length: 6 }, () => ball(0))]);
    expect(currentInnings(s)!.bowlers.b1.maidens).toBe(1);
    expect(validateBall(s, ball(1))).toMatch(/bowler/);
  });

  it('ends innings 1 after overs, sets target, and decides the chase', () => {
    const over = (r: number) => Array.from({ length: 6 }, () => ball(r));
    const ev: MatchEvent[] = [start, ...over(2), { t: 'new_bowler', player: 'b2' }, ...over(2)];
    let s = computeState(setup, ev);
    expect(s.status).toBe('innings_break');
    expect(s.target).toBe(25);
    expect(s.needs).toBe('openers');

    const chase: MatchEvent[] = [...ev, { t: 'start_innings', striker: 'b1', nonStriker: 'b2', bowler: 'a1' }, ...over(4)];
    s = computeState(setup, chase);
    expect(currentInnings(s)!.batting).toBe('B');
    const o = buildOverlay('Final', setup, s, defaultDisplay);
    expect(o.equation).toBe('Need 1 run off 6 balls');
    expect(o.firstInnings).toBe('LIO 24/0 (2.0)');

    s = computeState(setup, [...chase, { t: 'new_bowler', player: 'a2' }, ball(1)]);
    expect(s.status).toBe('completed');
    expect(s.result).toBe('Tigers won by 10 wickets (5 balls left)');
  });

  it('defending side wins by runs; tie detection', () => {
    const over = (r: number) => Array.from({ length: 6 }, () => ball(r));
    const first: MatchEvent[] = [start, ...over(1), { t: 'new_bowler', player: 'b2' }, ...over(1)];
    const base: MatchEvent[] = [...first, { t: 'start_innings', striker: 'b1', nonStriker: 'b2', bowler: 'a1' }];
    let s = computeState(setup, [...base, ...over(0), { t: 'new_bowler', player: 'a2' }, ...over(0)]);
    expect(s.result).toBe('Lions won by 12 runs');
    s = computeState(setup, [...base, ...over(1), { t: 'new_bowler', player: 'a2' }, ...over(1)]);
    expect(s.result).toBe('Match tied');
  });

  it('all out ends the innings', () => {
    const small: MatchSetup = { ...setup, playersPerSide: 3, oversPerInnings: 5 };
    const s = computeState(small, [
      start,
      ball(0, undefined, { wicket: { kind: 'bowled', playerOut: 'a1' } }),
      { t: 'new_batter', player: 'a3' },
      ball(0, undefined, { wicket: { kind: 'lbw', playerOut: 'a3' } }),
    ]);
    expect(s.status).toBe('innings_break');
    expect(currentInnings(s)!.endReason).toBe('All out');
  });

  it('validates impossible dismissals', () => {
    const s = computeState(setup, [start]);
    expect(validateBall(s, ball(0, 'noball', { wicket: { kind: 'bowled', playerOut: 'a1' } }))).toBeTruthy();
    expect(validateBall(s, ball(0, undefined, { wicket: { kind: 'bowled', playerOut: 'a2' } }))).toBeTruthy();
    expect(validateBall(s, ball(0, 'wide', { wicket: { kind: 'stumped', playerOut: 'a1' } }))).toBeNull();
  });

  it('flags fifties', () => {
    const ev: MatchEvent[] = [{ ...start, bowler: 'b1' } as MatchEvent];
    const big: MatchSetup = { ...setup, oversPerInnings: 20 };
    for (let i = 0; i < 9; i++) ev.push(ball(6));
    let s = computeState(big, ev);
    // 9 balls: a1 hits 6s on balls 1-6 (36), over ends → a2 on strike... need a new bowler first
    expect(s.needs).toBe('bowler');
    ev.splice(7, 0, { t: 'new_bowler', player: 'b2' });
    ev.push({ t: 'swap_strike' }, ball(6), ball(6), ball(4));
    s = computeState(big, ev);
    expect(s.highlight?.kind).toBe('fifty');
  });
});
