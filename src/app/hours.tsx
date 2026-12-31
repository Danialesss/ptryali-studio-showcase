"use client";

import { useRef } from "react";
import { demoDateRange, studio } from "../config/studio";

export function Hours() {
  const dialog = useRef<HTMLDialogElement>(null);
  return (
    <>
      <button className="hours" type="button" aria-haspopup="dialog" onClick={() => dialog.current?.showModal()}>
        <svg width="19" height="19" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.5" aria-hidden="true">
          <circle cx="12" cy="12" r="9.5" /><path d="M12 6v6l4 2" />
        </svg>
        View studio hours
      </button>
      <dialog ref={dialog} aria-labelledby="hours-heading">
        <div className="dialog-heading">
          <h2 id="hours-heading">Studio hours</h2>
          <button type="button" aria-label="Close studio hours" onClick={() => dialog.current?.close()}>×</button>
        </div>
        <p>{studio.name} · Daily, {demoDateRange}. Malaysia time (UTC+8).</p>
        <dl>
          {studio.windows.map(({name, start, end}) => (
            <div key={name}><dt>{name}</dt><dd><time>{start}</time> – <time>{end}</time></dd></div>
          ))}
        </dl>
        <p>Sessions last {studio.sessionMinutes} minutes. Our team uses the next {studio.cleaningMinutes} minutes to reset the room for the next guest.</p>
        <p>Please arrive 15 minutes early. If you arrive late, your session still ends at the scheduled time.</p>
      </dialog>
    </>
  );
}
