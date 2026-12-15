import Link from "next/link";

export default function NotFound() {
  return (
    <div className="doc-layout">
      <article className="doc">
        <header className="doc-header">
          <h1>Page not found</h1>
          <p className="lede">That page doesn&apos;t exist, or it moved.</p>
        </header>
        <Link href="/" className="glass-button prominent">Back to the docs</Link>
      </article>
    </div>
  );
}
