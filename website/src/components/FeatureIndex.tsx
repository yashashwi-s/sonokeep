"use client";

import Link from "@/components/IntentLink";
import { useEffect, useState } from "react";
import { FEATURES } from "@/data/features";
import { LAUNCH, LAUNCHED, say } from "@/lib/seo";
import { ColumnBrowserDemo } from "./ColumnBrowserDemo";

const allItems = FEATURES.flatMap(group => group.items);

export function FeatureIndex() {
  const [query, setQuery] = useState("");
  const [open, setOpen] = useState<string[]>([]);
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  const groups = FEATURES.map(group => ({
    ...group,
    items: group.items.filter(item => {
      const text = [group.name, item.title, item.benefit, ...item.details].join(" ").toLowerCase();
      return words.every(word => text.includes(word));
    }),
  })).filter(group => group.items.length);
  const matches = groups.flatMap(group => group.items);
  const expanded = matches.every(item => open.includes(item.id));

  useEffect(() => {
    function reveal() {
      const id = window.location.hash.slice(1);
      if (!allItems.some(item => item.id === id)) return;
      setQuery("");
      setOpen([id]);
      requestAnimationFrame(() => document.getElementById(id)?.scrollIntoView({ behavior: "instant" }));
    }
    // Reopening a collapsed feature through the same link fires no hashchange.
    function repeatLink(event: MouseEvent) {
      if (event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
      const link = event.target instanceof Element && event.target.closest("a");
      if (link && link.href === window.location.href) reveal();
    }
    reveal();
    window.addEventListener("hashchange", reveal);
    document.addEventListener("click", repeatLink);
    return () => {
      window.removeEventListener("hashchange", reveal);
      document.removeEventListener("click", repeatLink);
    };
  }, []);

  function search(value: string) {
    setQuery(value);
    setOpen(value.trim() ? allItems.map(item => item.id) : []);
    // The search box stays in reach while reading a long section.
    const index = document.getElementById("feature-index")!;
    if (index.getBoundingClientRect().top < 0) index.scrollIntoView({ behavior: "instant" });
  }

  return (
    <section className="wrap feature-index" id="feature-index" aria-labelledby="index-title">
      <div className="index-tools">
        <h2 id="index-title">Find a <em>feature.</em></h2>
        <p>{say(`SonoKeep 1.0 is on the Mac App Store. The rest arrives on ${LAUNCH}.`, "For Mac, iPhone and iPad.")}</p>
        <div className="index-search">
          <svg width="18" height="18" viewBox="0 0 20 20" aria-hidden="true" stroke="currentColor" strokeWidth="1.7" fill="none">
            <circle cx="8" cy="8" r="6" /><path d="M12.5 12.5 18 18" />
          </svg>
          <input type="search" value={query} onChange={e => search(e.target.value)} placeholder="Find a feature" aria-label="Search features and specifications" />
        </div>
        <nav aria-label="Feature topics">
          {groups.map(group => <a href={"#" + group.id} key={group.id}>{group.name}</a>)}
        </nav>
        <p role="status">{words.length ? matches.length + (matches.length === 1 ? " match" : " matches") : ""}</p>
        {matches.length > 0 && (
          <button type="button" className="toggle-details" onClick={() => setOpen(expanded ? [] : matches.map(item => item.id))}>
            {expanded ? "Hide technical details" : "Show technical details"}
          </button>
        )}
      </div>
      <div className="chapters-list">
        {groups.map(group => (
          <section key={group.id} id={group.id} aria-labelledby={group.id + "-title"}>
            <h3 id={group.id + "-title"}>{group.name}</h3>
            {group.items.map(item => {
              const visible = open.includes(item.id);
              return (
                <article key={item.id} id={item.id}>
                  <h4><button type="button" aria-expanded={visible} aria-controls={item.id + "-specs"}
                    onClick={() => setOpen(ids => visible ? ids.filter(id => id !== item.id) : [...ids, item.id])}>
                    {item.title}<span aria-hidden="true">{visible ? "−" : "+"}</span>
                  </button></h4>
                  <p>{item.benefit}{!LAUNCHED && item.upcoming && <em className="upcoming"> Coming {LAUNCH}.</em>}</p>
                  <div className="spec-notes" hidden={!visible} id={item.id + "-specs"}>
                    {visible && item.image && <img className="feature-shot" src={"/studio/" + item.image + ".webp"} alt={item.title + " in SonoKeep"} loading="lazy" decoding="async" />}
                    {item.details.map(line => <p key={line}>{line}</p>)}
                    {visible && item.id === "rehearsal" && <img className="feature-shot" src="/studio/folio.webp" alt="Annotated Folio with a timestamped note beside a booklet page on Mac" loading="lazy" decoding="async" />}
                    {item.id === "browse" && <ColumnBrowserDemo />}
                    {item.guide && <Link href={item.guide.href}>{item.guide.label} ↗</Link>}
                  </div>
                </article>
              );
            })}
          </section>
        ))}
        {!matches.length && (
          <div className="empty-search">
            <h3>No matching features</h3>
            <p>Try a file type like FLAC, or a task like importing playlists.</p>
            <button type="button" className="text-link" onClick={() => search("")}>Clear search</button>
          </div>
        )}
      </div>
    </section>
  );
}
