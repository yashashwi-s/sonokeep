import { notFound } from "next/navigation";
import { OVERVIEWS } from "@/data/overview";
import { longDate } from "@/lib/pages";
import { LAUNCH_DATE, LOCALES } from "@/lib/seo";

export function overviewFor(code: string) {
  const locale = LOCALES.find(entry => entry.code === code);
  if (!locale) notFound();
  return { locale, text: OVERVIEWS[locale.code](longDate(LAUNCH_DATE, locale.hreflang)) };
}
