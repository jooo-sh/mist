import fs from "node:fs";
import path from "node:path";
import { Marked, type Tokens } from "marked";

/** Sidebar order. Each slug is a file in `content/` ("" is `index.md`). */
export const NAV: { title: string; items: string[] }[] = [
  { title: "Getting started", items: ["", "install", "gateways"] },
  { title: "Using Mist", items: ["chats", "connectors", "notifications", "settings"] },
  { title: "For agents", items: ["agent-skill", "components"] },
  { title: "Gateway", items: ["mist-push"] },
  { title: "Contributing", items: ["development"] },
];

export const REPO = "https://github.com/jooo-sh/mist";
export const BASE = process.env.NEXT_PUBLIC_BASE_PATH ?? "";

const CONTENT = path.join(process.cwd(), "content");

export type TocItem = { id: string; text: string; depth: number };
export type Doc = { slug: string; title: string; description: string; html: string; toc: TocItem[] };
export type SearchEntry = { slug: string; page: string; heading: string; id: string; text: string };

export const allSlugs = () => NAV.flatMap((g) => g.items);

export const href = (slug: string) => (slug ? `/${slug}/` : "/");

function read(slug: string) {
  const raw = fs.readFileSync(path.join(CONTENT, `${slug || "index"}.md`), "utf8");
  const match = raw.match(/^---\n([\s\S]*?)\n---\n/);
  const meta: Record<string, string> = {};
  for (const line of match?.[1].split("\n") ?? []) {
    const i = line.indexOf(":");
    if (i > 0) meta[line.slice(0, i).trim()] = line.slice(i + 1).trim();
  }
  return { title: meta.title ?? slug, description: meta.description ?? "", body: match ? raw.slice(match[0].length) : raw };
}

const slugify = (s: string) =>
  s.toLowerCase().replace(/<[^>]+>/g, "").replace(/&[a-z]+;/g, "").replace(/[^\w\s-]/g, "").trim().replace(/\s+/g, "-");

const escape = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Root-relative links in Markdown need the base path; Next only adds it to <Link>. */
const withBase = (url: string) => (url.startsWith("/") && !url.startsWith("//") ? BASE + url : url);

function render(body: string) {
  const toc: TocItem[] = [];
  const seen = new Map<string, number>();
  const marked = new Marked({
    gfm: true,
    renderer: {
      heading({ tokens, depth }: Tokens.Heading) {
        const inner = this.parser.parseInline(tokens);
        let id = slugify(inner);
        const n = seen.get(id) ?? 0;
        seen.set(id, n + 1);
        if (n) id += `-${n}`;
        if (depth === 2 || depth === 3) toc.push({ id, text: inner.replace(/<[^>]+>/g, ""), depth });
        return `<h${depth} id="${id}"><a class="anchor" href="#${id}" aria-label="Link to this section">#</a>${inner}</h${depth}>\n`;
      },
      link({ href, title, tokens }: Tokens.Link) {
        const external = /^https?:/.test(href);
        const attrs = external ? ' target="_blank" rel="noreferrer"' : "";
        return `<a href="${escape(withBase(href))}"${title ? ` title="${escape(title)}"` : ""}${attrs}>${this.parser.parseInline(tokens)}</a>`;
      },
      image({ href, text }: Tokens.Image) {
        return `<img src="${escape(withBase(href))}" alt="${escape(text)}" loading="lazy">`;
      },
      code({ text, lang }: Tokens.Code) {
        const label = lang ? `<span>${escape(lang)}</span>` : "<span></span>";
        return `<div class="code"><div class="code-head">${label}<button type="button" class="copy">Copy</button></div><pre><code>${escape(text)}</code></pre></div>\n`;
      },
      table(token: Tokens.Table) {
        const head = token.header.map((c) => `<th>${this.parser.parseInline(c.tokens)}</th>`).join("");
        const rows = token.rows
          .map((r) => `<tr>${r.map((c) => `<td>${this.parser.parseInline(c.tokens)}</td>`).join("")}</tr>`)
          .join("");
        return `<div class="table"><table><thead><tr>${head}</tr></thead><tbody>${rows}</tbody></table></div>\n`;
      },
    },
  });
  const html = marked.parse(body, { async: false }) as string;
  return { html, toc };
}

export function getDoc(slug: string): Doc {
  const { title, description, body } = read(slug);
  return { slug, title, description, ...render(body) };
}

/** Prev and next pages in sidebar order, for the footer links. */
export function neighbours(slug: string) {
  const slugs = allSlugs();
  const i = slugs.indexOf(slug);
  const at = (j: number) => (j >= 0 && j < slugs.length ? { slug: slugs[j], title: read(slugs[j]).title } : null);
  return { prev: at(i - 1), next: at(i + 1) };
}

export function navWithTitles() {
  return NAV.map((g) => ({ title: g.title, items: g.items.map((slug) => ({ slug, title: read(slug).title })) }));
}

/** One entry per section, so search can jump straight to a heading. */
export function searchIndex(): SearchEntry[] {
  const entries: SearchEntry[] = [];
  for (const slug of allSlugs()) {
    const { title, body } = read(slug);
    let heading = title;
    let id = "";
    let text: string[] = [];
    const flush = () => {
      entries.push({ slug, page: title, heading, id, text: text.join(" ").replace(/\s+/g, " ").trim().slice(0, 400) });
      text = [];
    };
    let inCode = false;
    for (const line of body.split("\n")) {
      if (line.startsWith("```")) inCode = !inCode;
      const h = !inCode && line.match(/^#{2,3}\s+(.*)/);
      if (h) {
        flush();
        heading = h[1].replace(/`/g, "");
        id = slugify(h[1].replace(/`([^`]+)`/g, "$1"));
      } else if (!inCode) {
        text.push(line.replace(/[`*_>#|[\]]/g, "").replace(/\(([^)]*)\)/g, ""));
      }
    }
    flush();
  }
  return entries;
}
