import Image from "next/image";
import Link from "next/link";
import { Dashboard } from "./dashboard";
import "./dashboard.css";

export const metadata = {title:"Ptryali Studio | Booking management",robots:{index:false,follow:false}};

export default function AdminPage() {
  return (
    <div className="studio-admin">
      <a className="admin-skip-link" href="#admin-main">Skip to main content</a>
      <header className="admin-masthead">
        <div className="admin-shell">
          <Image src="/studio-logo.png" alt="Ptryali Studio Photography" width={220} height={220} preload unoptimized />
          <Link className="admin-back-link" href="/">Booking preview</Link>
        </div>
      </header>
      <Dashboard demo sandbox={false} />
    </div>
  );
}
