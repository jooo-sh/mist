import type { Metadata, Viewport } from "next";
import { Shell } from "@/components/Shell";
import { BASE, navWithTitles, REPO, searchIndex } from "@/lib/docs";
import "./globals.css";

export const metadata: Metadata = {
  title: { default: "Mist Docs", template: "%s · Mist Docs" },
  description: "A native iOS chat client for OpenClaw gateways.",
  icons: { icon: `${BASE}/logo.png`, apple: `${BASE}/logo.png` },
};

export const viewport: Viewport = { themeColor: "#090C12", colorScheme: "dark" };

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>
        <Shell nav={navWithTitles()} index={searchIndex()} repo={REPO}>
          {children}
        </Shell>
      </body>
    </html>
  );
}
