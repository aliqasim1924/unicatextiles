import { useEffect, useState } from 'react';
import { fetchMatchRow } from '../lib/api';
import { supabase } from '../lib/supabase';
import type { OverlayState } from '../lib/types';
import { ScoreBar } from '../components/ScoreBar';

/**
 * Transparent 1920×1080 scorebar for OBS / vMix / Streamlabs "Browser Source".
 * Not needed when streaming from the iPhone app (it draws the bar itself) — this is the fallback route.
 */
export function Overlay({ id }: { id: string }) {
  const [state, setState] = useState<OverlayState | null>(null);

  useEffect(() => {
    document.body.style.background = 'transparent';
    let alive = true;
    const refresh = () =>
      fetchMatchRow(id)
        .then((m) => alive && m.state && setState(m.state))
        .catch(() => undefined);
    refresh();
    const channel = supabase
      .channel(`overlay-${id}`)
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'matches', filter: `id=eq.${id}` }, (p) => {
        const s = (p.new as { state: OverlayState | null }).state;
        if (s) setState(s);
      })
      .subscribe();
    const poll = setInterval(refresh, 10000); // safety net if the realtime socket drops
    return () => {
      alive = false;
      clearInterval(poll);
      supabase.removeChannel(channel);
    };
  }, [id]);

  if (!state) return null;
  return (
    <div className="overlay-page">
      <ScoreBar s={state} transparent />
    </div>
  );
}
