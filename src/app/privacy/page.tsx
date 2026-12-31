import Link from "next/link";

export default function DemoDataNotice() {
  return (
    <main className="wrap season">
      <section>
        <h1>Demo data</h1>
        <p>Use fictional names and contact details. Reservations stay in a temporary database on this computer.</p>
        <p>Payments are simulated and email samples stay in the dashboard.</p>
        <p><Link href="/">Back to the booking demo</Link></p>
      </section>
    </main>
  );
}
