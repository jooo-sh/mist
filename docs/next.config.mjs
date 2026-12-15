// Static export for GitHub Pages. The deploy workflow sets BASE_PATH (e.g. "/mist")
// because a project site is served from a subfolder; locally it is empty.
const basePath = process.env.BASE_PATH ?? "";

/** @type {import('next').NextConfig} */
export default {
  output: "export",
  trailingSlash: true,
  basePath,
  images: { unoptimized: true },
  env: { NEXT_PUBLIC_BASE_PATH: basePath },
};
