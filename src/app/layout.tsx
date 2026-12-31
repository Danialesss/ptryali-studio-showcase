import type { Metadata } from "next";
import type { ReactNode } from "react";
import { studio } from "../config/studio";
import "@fontsource-variable/dm-sans";
import "@fontsource/cormorant-garamond/latin-500.css";
import "@fontsource/cormorant-garamond/latin-500-italic.css";
import "./globals.css";

export const metadata: Metadata = {
  title: `${studio.seasonName} | ${studio.name}`,
  description: "Choose a studio, package and session time for your Raya portraits at Ptryali Studio in Lenggong.",
  robots: { index: false, follow: false },
  icons: { icon: "/aperture.svg" },
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return <html lang="en-MY"><body>{children}</body></html>;
}
