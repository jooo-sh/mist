import Link from "next/link";
import { DocPage } from "@/components/DocPage";
import { BASE, getDoc } from "@/lib/docs";

const START = [
  { slug: "install", title: "Install", text: "Build and run it from Xcode." },
  { slug: "gateways", title: "Connect a gateway", text: "URL, token, pick your agents." },
  { slug: "components", title: "Components", text: "Card types for agents." },
  { slug: "notifications", title: "Notifications", text: "Replies while the app is closed." },
];

export default function Home() {
  const doc = getDoc("");
  const hero = (
    <header className="hero">
      <img src={`${BASE}/logo.png`} alt="" width={88} height={88} />
      <h1>Mist</h1>
      <p className="lede">{doc.description}</p>
      <div className="cards">
        {START.map((c) => (
          <Link key={c.slug} href={`/${c.slug}/`} className="card-link">
            <strong>{c.title}</strong>
            <span>{c.text}</span>
          </Link>
        ))}
      </div>
    </header>
  );
  return <DocPage doc={doc} hero={hero} />;
}
