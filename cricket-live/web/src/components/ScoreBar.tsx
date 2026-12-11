import { useEffect, useRef, useState } from 'react';
import type { OverlayState } from '../lib/types';

/**
 * Broadcast scorebar drawn on a fixed 1920×1080 canvas and scaled to fit its container.
 * The iPhone app draws the same layout natively (ios/CricketCam/Overlay/ScoreBarRenderer.swift).
 */
export function ballClass(b: string): string {
  if (b.includes('W')) return 'b-w';
  if (b === '6') return 'b-6';
  if (b === '4') return 'b-4';
  if (/wd|nb|b|lb/.test(b)) return 'b-x';
  if (b === '0') return 'b-0';
  return 'b-r';
}

export function ScoreBar({ s, transparent = false }: { s: OverlayState; transparent?: boolean }) {
  const wrap = useRef<HTMLDivElement>(null);
  const [scale, setScale] = useState(1);
  const [popup, setPopup] = useState<OverlayState['highlight']>(null);
  const seen = useRef<number | null>(s.highlight?.id ?? null);

  useEffect(() => {
    const el = wrap.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setScale(el.clientWidth / 1920));
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  useEffect(() => {
    const h = s.highlight;
    // ids only grow (the scorer stamps them with the time), so an undo never replays an old popup.
    if (h && (seen.current == null || h.id > seen.current)) {
      seen.current = h.id;
      setPopup(h);
      const t = setTimeout(() => setPopup(null), 5000);
      return () => clearTimeout(t);
    }
  }, [s.highlight]);

  const strip =
    s.banner ??
    s.result ??
    (s.equation ? [s.equation, s.rrr ? `RRR ${s.rrr}` : null].filter(Boolean).join('  •  ') : null);
  const stripSub = s.firstInnings && !s.result ? s.firstInnings : null;

  return (
    <div ref={wrap} className={`sb-wrap ${transparent ? 'sb-transparent' : ''}`}>
      <div className="sb-canvas" style={{ transform: `scale(${scale})` }}>
        {s.showOverlay && (
          <>
            {popup && <div className={`sb-popup sb-popup-${popup.kind}`}>{popup.text}</div>}
            {(strip || stripSub) && (
              <div className="sb-strip">
                {stripSub && <span className="sb-strip-sub">{stripSub}</span>}
                {strip && <span>{strip}</span>}
              </div>
            )}
            <div className="sb-bar">
              <div className="sb-team" style={{ background: s.battingColor }}>
                <span className="sb-short">{s.battingShort}</span>
                <span className="sb-score">
                  {s.runs}-{s.wickets}
                </span>
              </div>
              <div className="sb-overs">
                <span className="sb-big">{s.overs}</span>
                <span className="sb-label">OVERS ({s.oversLimit})</span>
              </div>
              <div className="sb-batters">
                {[s.striker, s.nonStriker].map((b, i) => (
                  <div key={i} className={`sb-batter ${i === 0 ? 'sb-on-strike' : ''}`}>
                    <span className="sb-name">
                      {i === 0 && b ? '▸ ' : ''}
                      {b?.name ?? ''}
                    </span>
                    {b && (
                      <span className="sb-fig">
                        {b.runs} <small>({b.balls})</small>
                      </span>
                    )}
                  </div>
                ))}
              </div>
              <div className="sb-bowler">
                <div className="sb-bowler-line">
                  <span className="sb-name">{s.bowler?.name ?? ''}</span>
                  {s.bowler && (
                    <span className="sb-fig">
                      {s.bowler.figures} <small>({s.bowler.overs})</small>
                    </span>
                  )}
                </div>
                <div className="sb-over">
                  {s.thisOver.slice(-8).map((b, i) => (
                    <span key={i} className={`sb-ball ${ballClass(b)}`}>
                      {b === '0' ? '•' : b}
                    </span>
                  ))}
                </div>
              </div>
              <div className="sb-info" style={{ borderColor: s.bowlingColor }}>
                <span className="sb-label">vs {s.bowlingShort}</span>
                <span className="sb-mid">CRR {s.crr}</span>
                {s.target != null && s.innings === 2 && <span className="sb-label">TARGET {s.target}</span>}
              </div>
            </div>
          </>
        )}
      </div>
    </div>
  );
}
