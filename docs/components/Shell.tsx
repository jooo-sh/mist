"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useEffect, useMemo, useRef, useState } from "react";
import type { SearchEntry } from "@/lib/docs";

type Nav = { title: string; items: { slug: string; title: string }[] }[];

const BASE = process.env.NEXT_PUBLIC_BASE_PATH ?? "";
const href = (slug: string) => (slug ? `/${slug}/` : "/");

export function Shell({ nav, index, repo, children }: { nav: Nav; index: SearchEntry[]; repo: string; children: React.ReactNode }) {
  const pathname = usePathname();
  const [menuOpen, setMenuOpen] = useState(false);
  const [searchOpen, setSearchOpen] = useState(false);

  useEffect(() => setMenuOpen(false), [pathname]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const typing = e.target instanceof HTMLElement && /INPUT|TEXTAREA/.test(e.target.tagName);
      if ((e.key === "k" && (e.metaKey || e.ctrlKey)) || (e.key === "/" && !typing)) {
        e.preventDefault();
        setSearchOpen(true);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  // Copy buttons on code blocks (the Markdown is rendered to plain HTML at build time).
  useEffect(() => {
    const onClick = (e: MouseEvent) => {
      const button = (e.target as HTMLElement).closest<HTMLButtonElement>(".code .copy");
      const code = button?.closest(".code")?.querySelector("code");
      if (!button || !code) return;
      navigator.clipboard.writeText(code.textContent ?? "").then(() => {
        button.textContent = "Copied";
        setTimeout(() => (button.textContent = "Copy"), 1400);
      });
    };
    document.addEventListener("click", onClick);
    return () => document.removeEventListener("click", onClick);
  }, []);

  return (
    <>
      <header className="topbar">
        <button className="icon-button menu-button" aria-label="Menu" aria-expanded={menuOpen} onClick={() => setMenuOpen((v) => !v)}>
          <svg width="20" height="20" viewBox="0 0 20 20" aria-hidden>
            <path d="M3 6h14M3 10h14M3 14h14" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" />
          </svg>
        </button>
        <Link href="/" className="brand">
          <img src={`${BASE}/logo.png`} alt="" width={26} height={26} />
          <span>Mist</span>
          <span className="brand-tag">Docs</span>
        </Link>
        <button className="search-pill" onClick={() => setSearchOpen(true)}>
          <svg width="15" height="15" viewBox="0 0 20 20" aria-hidden>
            <circle cx="9" cy="9" r="6" stroke="currentColor" strokeWidth="2" fill="none" />
            <path d="M13.5 13.5 17 17" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />
          </svg>
          <span>Search</span>
          <kbd>⌘K</kbd>
        </button>
        <a className="glass-button" href={repo} target="_blank" rel="noreferrer">GitHub</a>
      </header>

      <div className="frame">
        <aside className={`sidebar${menuOpen ? " open" : ""}`}>
          <nav>
            {nav.map((group) => (
              <div key={group.title} className="nav-group">
                <div className="nav-title">{group.title}</div>
                {group.items.map((item) => {
                  const active = pathname === href(item.slug) || pathname === href(item.slug).slice(0, -1);
                  return (
                    <Link key={item.slug} href={href(item.slug)} className={`nav-link${active ? " active" : ""}`}>
                      {item.title}
                    </Link>
                  );
                })}
              </div>
            ))}
          </nav>
        </aside>
        {menuOpen && <div className="scrim" onClick={() => setMenuOpen(false)} />}
        <div className="page">{children}</div>
      </div>

      {searchOpen && <Search index={index} onClose={() => setSearchOpen(false)} />}
    </>
  );
}

function Search({ index, onClose }: { index: SearchEntry[]; onClose: () => void }) {
  const [query, setQuery] = useState("");
  const [selected, setSelected] = useState(0);
  const input = useRef<HTMLInputElement>(null);
  const list = useRef<HTMLDivElement>(null);

  useEffect(() => input.current?.focus(), []);

  const results = useMemo(() => {
    const words = query.toLowerCase().split(/\s+/).filter(Boolean);
    if (!words.length) return [];
    return index
      .map((e) => {
        const heading = e.heading.toLowerCase();
        const page = e.page.toLowerCase();
        const text = e.text.toLowerCase();
        let score = 0;
        for (const w of words) {
          if (heading.includes(w)) score += 6;
          else if (page.includes(w)) score += 3;
          else if (text.includes(w)) score += 1;
          else return null;
        }
        return { entry: e, score };
      })
      .filter((r): r is { entry: SearchEntry; score: number } => r !== null)
      .sort((a, b) => b.score - a.score)
      .slice(0, 12)
      .map((r) => r.entry);
  }, [query, index]);

  useEffect(() => setSelected(0), [query]);
  useEffect(() => {
    list.current?.querySelector(".result.selected")?.scrollIntoView({ block: "nearest" });
  }, [selected]);

  const go = (e: SearchEntry) => {
    window.location.href = `${BASE}${href(e.slug)}${e.id ? `#${e.id}` : ""}`;
    onClose();
  };

  const snippet = (text: string) => {
    const word = query.toLowerCase().split(/\s+/).find((w) => text.toLowerCase().includes(w));
    const at = word ? Math.max(0, text.toLowerCase().indexOf(word) - 40) : 0;
    return (at ? "…" : "") + text.slice(at, at + 140) + (text.length > at + 140 ? "…" : "");
  };

  return (
    <div className="search-backdrop" onClick={onClose}>
      <div className="search-panel" role="dialog" aria-label="Search" onClick={(e) => e.stopPropagation()}>
        <input
          ref={input}
          value={query}
          placeholder="Search the docs"
          onChange={(e) => setQuery(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === "Escape") onClose();
            if (e.key === "ArrowDown") (e.preventDefault(), setSelected((s) => Math.min(s + 1, results.length - 1)));
            if (e.key === "ArrowUp") (e.preventDefault(), setSelected((s) => Math.max(s - 1, 0)));
            if (e.key === "Enter" && results[selected]) go(results[selected]);
          }}
        />
        <div className="results" ref={list}>
          {query && !results.length && <div className="empty">No results for “{query}”</div>}
          {results.map((r, i) => (
            <button
              key={`${r.slug}#${r.id}`}
              className={`result${i === selected ? " selected" : ""}`}
              onMouseEnter={() => setSelected(i)}
              onClick={() => go(r)}
            >
              <div className="result-title">
                {r.heading}
                {r.heading !== r.page && <span className="result-page">{r.page}</span>}
              </div>
              {r.text && <div className="result-text">{snippet(r.text)}</div>}
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
