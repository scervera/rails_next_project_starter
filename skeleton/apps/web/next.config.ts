import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // Required by apps/web/Dockerfile: produces .next/standalone with a minimal server.js.
  output: "standalone",
  poweredByHeader: false,
};

export default nextConfig;
