export type TeamKey = 'A' | 'B';

export interface Player {
  id: string;
  name: string;
}

export interface TeamSetup {
  name: string;
  short: string; // 2–4 letter code shown on the scorebar
  color: string; // hex, e.g. #0F766E
  players: Player[];
}

export interface MatchSetup {
  teams: Record<TeamKey, TeamSetup>;
  oversPerInnings: number;
  playersPerSide: number; // all out at playersPerSide - 1 wickets
  battingFirst: TeamKey;
  tossText?: string;
  venue?: string;
}

export type ExtraType = 'wide' | 'noball' | 'bye' | 'legbye';

export type WicketKind =
  | 'bowled'
  | 'caught'
  | 'lbw'
  | 'run_out'
  | 'stumped'
  | 'hit_wicket'
  | 'retired_out'
  | 'other';

export interface Wicket {
  kind: WicketKind;
  playerOut: string; // player id
  fielder?: string; // player id (bowling side)
}

/**
 * runs meaning:
 *  - no extra:  runs off the bat
 *  - wide:      runs taken on top of the 1-run wide penalty (4 = wide that went for four)
 *  - noball:    runs on top of the 1-run penalty; off the bat unless nbRunsAre says byes/legbyes
 *  - bye/legbye: byes or leg byes run
 */
export interface BallEvent {
  t: 'ball';
  runs: number;
  extra?: ExtraType;
  nbRunsAre?: 'bat' | 'bye' | 'legbye';
  wicket?: Wicket;
}

export type MatchEvent =
  | { t: 'start_innings'; striker: string; nonStriker: string; bowler: string }
  | BallEvent
  | { t: 'new_batter'; player: string }
  | { t: 'new_bowler'; player: string }
  | { t: 'swap_strike' }
  | { t: 'end_innings'; reason?: string };

export interface BatterStats {
  id: string;
  runs: number;
  balls: number;
  fours: number;
  sixes: number;
  out: boolean;
  howOut?: string;
}

export interface BowlerStats {
  id: string;
  legalBalls: number;
  runs: number;
  wickets: number;
  maidens: number;
  wides: number;
  noballs: number;
}

export interface InningsState {
  number: number;
  batting: TeamKey;
  bowling: TeamKey;
  runs: number;
  wickets: number;
  legalBalls: number;
  extras: { wide: number; noball: number; bye: number; legbye: number };
  striker: string | null;
  nonStriker: string | null;
  bowler: string | null;
  previousOverBowler: string | null;
  batters: Record<string, BatterStats>;
  battingOrder: string[];
  bowlers: Record<string, BowlerStats>;
  bowlingOrder: string[];
  thisOver: string[];
  overRunsAgainstBowler: number;
  overJustCompleted: boolean;
  partnership: { runs: number; balls: number };
  fallOfWickets: { score: number; wicket: number; player: string; overs: string }[];
  complete: boolean;
  endReason?: string;
}

export type Needs = 'openers' | 'batter' | 'bowler' | null;

export type HighlightKind = 'four' | 'six' | 'wicket' | 'fifty' | 'hundred' | 'innings_end' | 'result';

export interface Highlight {
  id: number; // event index; unique per match, so the phone shows each popup once
  kind: HighlightKind;
  text: string;
}

export interface MatchState {
  status: 'setup' | 'live' | 'innings_break' | 'completed';
  innings: InningsState[];
  target: number | null;
  result: string | null;
  needs: Needs;
  highlight: Highlight | null;
  eventCount: number;
}

/** Display settings the scorer controls directly (not part of the ball-by-ball log). */
export interface DisplaySettings {
  showOverlay: boolean;
  banner: string | null;
  showThisOver: boolean;
}

export const defaultDisplay: DisplaySettings = { showOverlay: true, banner: null, showThisOver: true };

/**
 * The compact snapshot the phone (and the browser overlay) render.
 * This is the contract between the scorer and the camera app — keep in sync with
 * ios/CricketCam/Models/OverlayState.swift.
 */
export interface OverlayState {
  v: 1;
  title: string;
  status: MatchState['status'];
  showOverlay: boolean;
  banner: string | null;
  battingShort: string;
  battingName: string;
  battingColor: string;
  bowlingShort: string;
  bowlingName: string;
  bowlingColor: string;
  innings: number;
  runs: number;
  wickets: number;
  overs: string;
  oversLimit: number;
  crr: string;
  target: number | null;
  equation: string | null; // "Need 45 off 30 balls"
  rrr: string | null;
  firstInnings: string | null; // "PAK 180/6 (20)"
  striker: { name: string; runs: number; balls: number } | null;
  nonStriker: { name: string; runs: number; balls: number } | null;
  bowler: { name: string; figures: string; overs: string } | null;
  thisOver: string[];
  partnership: string | null;
  highlight: Highlight | null;
  result: string | null;
  updatedAt: string;
}
