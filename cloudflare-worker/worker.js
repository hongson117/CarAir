// Cloudflare Edge Worker serving the CarAir Official Sileo / Zebra / APT Repository
// Upstream storage: https://raw.githubusercontent.com/hongson117/CarAir/sileo-repo

const UPSTREAM_BASE = "https://raw.githubusercontent.com/hongson117/CarAir/sileo-repo";

function contentTypeForPath(path) {
  if (path.endsWith(".deb")) return "application/vnd.debian.binary-package";
  if (path.endsWith(".gz")) return "application/gzip";
  if (path.endsWith(".bz2")) return "application/x-bzip2";
  if (path.endsWith(".xz")) return "application/x-xz";
  if (path.endsWith(".zst")) return "application/zstd";
  if (path.endsWith(".json")) return "application/json; charset=utf-8";
  if (path.endsWith(".png")) return "image/png";
  if (path.endsWith(".jpg") || path.endsWith(".jpeg")) return "image/jpeg";
  if (path.endsWith(".html")) return "text/html; charset=utf-8";
  if (path === "/Release" || path === "/Packages") return "text/plain; charset=utf-8";
  return "application/octet-stream";
}

function normalizeAptPath(rawPathname) {
  // Collapse APT flat-repo "/./Release", "//Packages.xz", etc.
  let p = rawPathname.replace(/\/(\.\/)+/g, "/").replace(/\/{2,}/g, "/");
  if (p === "" || p === "/" || p === "/.") {
    return "/index.html";
  }
  // Remove trailing slash for file lookups
  if (p.length > 1 && p.endsWith("/")) {
    p = p.slice(0, -1);
  }
  return p;
}

export default {
  async fetch(request) {
    if (request.method === "OPTIONS") {
      return new Response(null, {
        status: 204,
        headers: {
          "Access-Control-Allow-Origin": "*",
          "Access-Control-Allow-Methods": "GET, HEAD, OPTIONS",
          "Access-Control-Allow-Headers": "*",
        },
      });
    }

    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", { status: 405 });
    }

    const url = new URL(request.url);
    const normPath = normalizeAptPath(url.pathname);

    // Sileo optional payment probe endpoints -> immediate clean 404
    if (normPath === "/payment_endpoint" || normPath === "/PaymentEndpoint") {
      return new Response("Not Found", { status: 404 });
    }

    const isImmutableDeb = normPath.startsWith("/debs/") && normPath.endsWith(".deb");
    const ttl = isImmutableDeb ? 86400 : 30;
    const upstreamUrl = `${UPSTREAM_BASE}${normPath}`;

    const upstreamResp = await fetch(upstreamUrl, {
      method: "GET",
      cf: {
        cacheTtl: ttl,
        cacheEverything: true,
      },
      headers: {
        "User-Agent": "CarAir-Cloudflare-APT-Edge/1.1",
      },
    });

    if (!upstreamResp.ok) {
      return new Response(`Not Found: ${normPath}`, {
        status: upstreamResp.status === 404 ? 404 : 502,
        headers: {
          "Content-Type": "text/plain; charset=utf-8",
          "Access-Control-Allow-Origin": "*",
        },
      });
    }

    // Buffer exact bytes and serve with encodeBody: "manual" so Cloudflare NEVER re-compresses
    // Packages.gz / Packages.bz2 / Packages.xz / *.deb (preserving exact APT SHA256 checksums!)
    const buf = await upstreamResp.arrayBuffer();
    const mime = contentTypeForPath(normPath);

    const headers = new Headers();
    headers.set("Content-Type", mime);
    headers.set("Content-Length", String(buf.byteLength));
    headers.set("Accept-Ranges", "bytes");
    headers.set("Access-Control-Allow-Origin", "*");
    headers.set("X-CarAir-Repo", "1.1");
    headers.set(
      "Cache-Control",
      isImmutableDeb ? "public, max-age=86400" : "public, max-age=30, must-revalidate"
    );

    if (request.method === "HEAD") {
      return new Response(null, { status: 200, headers });
    }

    return new Response(buf, {
      status: 200,
      encodeBody: "manual",
      headers,
    });
  },
};
