import { useEffect, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { configured, supabase } from './lib/supabase';
import { Login } from './pages/Login';
import { Matches } from './pages/Matches';
import { NewMatch } from './pages/NewMatch';
import { Scorer } from './pages/Scorer';
import { Overlay } from './pages/Overlay';

function useHash() {
  const [hash, setHash] = useState(window.location.hash);
  useEffect(() => {
    const on = () => setHash(window.location.hash);
    window.addEventListener('hashchange', on);
    return () => window.removeEventListener('hashchange', on);
  }, []);
  return hash.replace(/^#/, '') || '/';
}

export const go = (path: string) => {
  window.location.hash = path;
};

export function App() {
  const path = useHash();
  const [session, setSession] = useState<Session | null | undefined>(undefined);

  useEffect(() => {
    supabase.auth.getSession().then(({ data }) => setSession(data.session));
    const { data } = supabase.auth.onAuthStateChange((_e, s) => setSession(s));
    return () => data.subscription.unsubscribe();
  }, []);

  if (!configured) {
    return (
      <div className="page">
        <div className="card error">
          Supabase is not configured. Copy <code>.env.example</code> to <code>.env</code>, fill in your project URL and anon
          key, then restart <code>npm run dev</code>.
        </div>
      </div>
    );
  }

  // The browser overlay (for OBS / vMix) is public and needs no login.
  const overlay = path.match(/^\/overlay\/([\w-]+)/);
  if (overlay) return <Overlay id={overlay[1]} />;

  if (session === undefined) return <div className="page muted">Loading…</div>;
  if (!session) return <Login />;

  const match = path.match(/^\/match\/([\w-]+)/);
  if (match) return <Scorer id={match[1]} />;
  if (path === '/new') return <NewMatch />;
  return <Matches email={session.user.email ?? ''} />;
}
