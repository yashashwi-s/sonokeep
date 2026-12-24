import { LOCALES, type LocaleCode } from "@/lib/seo";

// Plain links between the languages. Nobody is ever redirected.
export function LanguageLinks({ current }: { current?: LocaleCode }) {
  return (
    <nav className="footer-family" aria-label="Languages">
      <a href="/" hrefLang="en" lang="en" aria-current={current ? undefined : "true"}>English</a>
      {LOCALES.map(({ code, hreflang, name }) => (
        <a key={code} href={"/" + code} hrefLang={hreflang} lang={hreflang} aria-current={current === code ? "true" : undefined}>{name}</a>
      ))}
    </nav>
  );
}
