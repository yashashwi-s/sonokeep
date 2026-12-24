import type { Metadata, Viewport } from "next";
import "./globals.css";
import "./listening-room.css";

export const metadata: Metadata = {
  icons: {
    icon: [
      { url: "/favicon.svg", type: "image/svg+xml" },
      { url: "/assets/favicon-32.png", sizes: "32x32", type: "image/png" },
      { url: "/assets/favicon-16.png", sizes: "16x16", type: "image/png" },
    ],
    apple: [{ url: "/assets/apple-touch-icon.png", sizes: "180x180" }],
  },
  manifest: "/site.webmanifest",
};

export const viewport: Viewport = {
  width: "device-width",
  initialScale: 1,
  themeColor: [
    { media: "(prefers-color-scheme: light)", color: "#faf9f6" },
    { media: "(prefers-color-scheme: dark)", color: "#101113" },
  ],
};

// Each language has its own <html lang>, so the document itself lives in
// components/Shell.tsx and is rendered by the layouts one level down.
export default function RootLayout({ children }: Readonly<{ children: React.ReactNode }>) {
  return children;
}
