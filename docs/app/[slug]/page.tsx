import type { Metadata } from "next";
import { DocPage } from "@/components/DocPage";
import { allSlugs, getDoc } from "@/lib/docs";

type Props = { params: Promise<{ slug: string }> };

export const dynamicParams = false;

export function generateStaticParams() {
  return allSlugs().filter(Boolean).map((slug) => ({ slug }));
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const doc = getDoc((await params).slug);
  return { title: doc.title, description: doc.description };
}

export default async function Page({ params }: Props) {
  return <DocPage doc={getDoc((await params).slug)} />;
}
