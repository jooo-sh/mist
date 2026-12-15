import Link from "next/link";
import { type Doc, href, neighbours, REPO } from "@/lib/docs";

export function DocPage({ doc, hero }: { doc: Doc; hero?: React.ReactNode }) {
  const { prev, next } = neighbours(doc.slug);
  return (
    <div className="doc-layout">
      <article className="doc">
        {hero ?? (
          <header className="doc-header">
            <h1>{doc.title}</h1>
            {doc.description && <p className="lede">{doc.description}</p>}
          </header>
        )}
        <div className="prose" dangerouslySetInnerHTML={{ __html: doc.html }} />

        <footer className="doc-footer">
          <div className="pager">
            {prev ? (
              <Link href={href(prev.slug)} className="pager-link">
                <span>Previous</span>
                {prev.title}
              </Link>
            ) : <span />}
            {next && (
              <Link href={href(next.slug)} className="pager-link next">
                <span>Next</span>
                {next.title}
              </Link>
            )}
          </div>
          <a className="edit-link" href={`${REPO}/edit/main/docs/content/${doc.slug || "index"}.md`} target="_blank" rel="noreferrer">
            Edit this page on GitHub
          </a>
        </footer>
      </article>

      {doc.toc.length > 1 && (
        <aside className="toc">
          <div className="toc-title">On this page</div>
          {doc.toc.map((t) => (
            <a key={t.id} href={`#${t.id}`} className={t.depth === 3 ? "sub" : undefined}>
              {t.text}
            </a>
          ))}
        </aside>
      )}
    </div>
  );
}
