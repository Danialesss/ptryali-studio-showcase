import Image from "next/image";
import Link from "next/link";
import { studio } from "../config/studio";
import { Hours } from "./hours";
import { SessionPreview } from "./session-preview";

export default function Home() {
  return (
    <>
      <header>
        <div className="wrap masthead">
          <Image className="logo" src="/studio-logo.png" alt={studio.name} width={447} height={447} unoptimized preload />
          <Hours />
        </div>
      </header>
      <SessionPreview
        preview
        practice
        sandbox={false}
        publicCheckout
        checkoutPreviewTime={new Date().toISOString()}
        intro={
          <>
            <p className="eyebrow">{studio.name} · {studio.seasonName}</p>
            <h1 id="title" lang="ms-MY">Abadikan kasih, <em>raikan Syawal</em></h1>
            <p className="subtitle">{studio.sessionMinutes}-minute sessions <span>·</span> Malaysia time (UTC+8)</p>
            <p className="notice">Use fictional details and an email ending in @example.test. Payments are simulated.</p>
            <p className="notice"><Link href="/admin">Open the Owner and Staff demo</Link></p>
          </>
        }
      />
      <footer className="wrap">Local demo · <Link href="/privacy">Demo data notice</Link></footer>
    </>
  );
}
