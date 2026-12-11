import { supabase } from './supabase';
import type { DisplaySettings, MatchEvent, MatchSetup, MatchState, OverlayState } from './types';

export interface MatchRow {
  id: string;
  owner_id: string;
  title: string;
  setup: MatchSetup;
  display: DisplaySettings;
  state: OverlayState | null;
  status: MatchState['status'];
  created_at: string;
  updated_at: string;
}

function check<T>(res: { data: T; error: { message: string } | null }): T {
  if (res.error) throw new Error(res.error.message);
  return res.data;
}

/** The signed-in scorer's own matches (everyone can read all matches, so filter by owner). */
export async function listMatches(): Promise<MatchRow[]> {
  const { data } = await supabase.auth.getUser();
  const uid = data.user?.id ?? '';
  return check(
    await supabase.from('matches').select('*').eq('owner_id', uid).order('updated_at', { ascending: false }).limit(100),
  ) as MatchRow[];
}

export async function createMatch(title: string, setup: MatchSetup): Promise<MatchRow> {
  return check(await supabase.from('matches').insert({ title, setup }).select('*').single()) as MatchRow;
}

export async function deleteMatch(id: string) {
  check(await supabase.from('matches').delete().eq('id', id));
}

export async function loadMatch(id: string): Promise<{ match: MatchRow; events: MatchEvent[] }> {
  const match = check(await supabase.from('matches').select('*').eq('id', id).single()) as MatchRow;
  const rows = check(
    await supabase.from('match_events').select('seq,payload').eq('match_id', id).order('seq', { ascending: true }),
  ) as { seq: number; payload: MatchEvent }[];
  return { match, events: rows.map((r) => r.payload) };
}

export async function fetchMatchRow(id: string): Promise<MatchRow> {
  return check(await supabase.from('matches').select('*').eq('id', id).single()) as MatchRow;
}

/** seq is 1-based and must equal the event's position; the unique index rejects duplicates. */
export async function appendEvent(matchId: string, seq: number, payload: MatchEvent) {
  check(await supabase.from('match_events').insert({ match_id: matchId, seq, payload }));
}

export async function deleteEvent(matchId: string, seq: number) {
  check(await supabase.from('match_events').delete().eq('match_id', matchId).eq('seq', seq));
}

export async function publish(
  matchId: string,
  fields: Partial<Pick<MatchRow, 'state' | 'status' | 'setup' | 'display' | 'title'>>,
) {
  check(await supabase.from('matches').update(fields).eq('id', matchId));
}
