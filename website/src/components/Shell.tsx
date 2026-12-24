import type { ReactNode } from "react";
import { Analytics } from "@vercel/analytics/next";
import { SpeedInsights } from "@vercel/speed-insights/next";

const THEME_INIT_SCRIPT = `(function(){try{var t=localStorage.getItem("sonokeep-theme");if(t==="light"){document.documentElement.setAttribute("data-theme",t);}}catch(e){}})();`;

interface ShellProps {
  lang?: string;
  skipLabel?: string;
  header: ReactNode;
  footer: ReactNode;
  children: ReactNode;
}

// The document around every page. English pages and translated overviews
// share it, so only the language, header and footer differ.
export function Shell({ lang = "en", skipLabel = "Skip to main content", header, footer, children }: ShellProps) {
  return (
    <html lang={lang} data-theme="dark" suppressHydrationWarning>
      <head>
        <link rel="preload" href="/fonts/inter.woff2" as="font" type="font/woff2" crossOrigin="anonymous" />
        <link rel="preload" href="/fonts/instrument-italic.woff2" as="font" type="font/woff2" crossOrigin="anonymous" />
        <script dangerouslySetInnerHTML={{ __html: THEME_INIT_SCRIPT }} />
      </head>
      <body>
        <a className="skip-link" href="#main">
          {skipLabel}
        </a>
        {header}
        <main id="main">{children}</main>
        {footer}
        <Analytics />
        <SpeedInsights />
      </body>
    </html>
  );
}
