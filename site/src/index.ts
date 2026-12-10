interface Env {
  RELEASES: R2Bucket;
}

const RELEASE = {
  version: "2.2.1",
  filename: "xsComic-2.2.1-arm64.dmg",
  sha256: "8b5095bc18ff6d000bb9780c959cf2833eeea1941b7fab65e110947b4a2cb6d7",
  githubUrl: "https://github.com/linusmixson/xsComic",
} as const;

const HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>xsComic</title>
  <meta name="description" content="xsComic — native macOS comic book reader for Apple Silicon.">
  <meta name="theme-color" content="#ffffff">
  <link rel="icon" type="image/svg+xml" href="/favicon.svg">
  <style>
    *, *::before, *::after { box-sizing: border-box; }
    html, body { height: 100%; margin: 0; }
    body {
      background: #ffffff;
      color: #092346;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif;
      -webkit-font-smoothing: antialiased;
      text-rendering: optimizeLegibility;
      display: flex;
      align-items: center;
      justify-content: center;
      min-height: 100dvh;
      padding: clamp(24px, 4vw, 48px);
    }
    main {
      display: flex;
      flex-direction: column;
      align-items: center;
      text-align: center;
      width: 100%;
      max-width: 960px;
    }
    .sr-only {
      position: absolute;
      width: 1px;
      height: 1px;
      padding: 0;
      margin: -1px;
      overflow: hidden;
      clip: rect(0, 0, 0, 0);
      white-space: nowrap;
      border: 0;
    }
    .brand {
      display: block;
      width: min(680px, 88vw);
      height: auto;
      user-select: none;
      -webkit-user-drag: none;
    }
    .meta {
      margin-top: clamp(24px, 3.8vh, 40px);
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: center;
      gap: 8px 12px;
      font-size: 14px;
      line-height: 1.5;
      color: #4a5568;
    }
    .dl {
      display: inline-flex;
      align-items: center;
      gap: 5px;
      color: #092346;
      font-weight: 600;
      text-decoration: none;
      transition: color 140ms ease;
    }
    .dl:hover, .dl:focus-visible {
      color: #e62f27;
      outline: none;
    }
    .dl:focus-visible, .gh:focus-visible, .sha:focus-visible {
      outline: 2px solid #e62f27;
      outline-offset: 3px;
      border-radius: 4px;
    }
    .sep {
      color: #c2c8d1;
      user-select: none;
    }
    .sha {
      font-family: ui-monospace, "SF Mono", SFMono-Regular, Menlo, Consolas, monospace;
      font-size: 11.5px;
      color: #5c6675;
      word-break: break-all;
      cursor: pointer;
      transition: color 140ms ease;
    }
    .sha:hover { color: #092346; }
    .sha.copied { color: #1d7a46; }
    .gh {
      display: inline-flex;
      align-items: center;
      color: #092346;
      text-decoration: none;
      transition: color 140ms ease;
    }
    .gh:hover, .gh:focus-visible { color: #e62f27; }
    .icon { display: block; flex-shrink: 0; }
  </style>
</head>
<body>
  <main>
    <h1 class="sr-only">xsComic</h1>
    <img class="brand" src="/lockup.webp?v=2" alt="xsComic" width="760" height="816" decoding="async" fetchpriority="high">
    <div class="meta">
      <a class="dl" href="/download/${RELEASE.filename}" download="${RELEASE.filename}">
        <span>Version ${RELEASE.version}</span>
        <svg class="icon" width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
          <path d="M12 3v12"/>
          <path d="m7 10 5 5 5-5"/>
          <path d="M5 20h14"/>
        </svg>
      </a>
      <span class="sep" aria-hidden="true">&bull;</span>
      <code class="sha" id="sha" tabindex="0" role="button" title="Click to copy SHA-256">${RELEASE.sha256}</code>
      <span class="sep" aria-hidden="true">&bull;</span>
      <a class="gh" href="${RELEASE.githubUrl}" target="_blank" rel="noopener noreferrer" aria-label="xsComic on GitHub">
        <svg class="icon" width="18" height="18" viewBox="0 0 24 24" fill="currentColor" aria-hidden="true">
          <path d="M12 .5C5.65.5.5 5.65.5 12c0 5.08 3.29 9.39 7.86 10.91.58.11.79-.25.79-.56 0-.28-.01-1.02-.02-2-3.2.7-3.88-1.54-3.88-1.54-.52-1.33-1.28-1.69-1.28-1.69-1.05-.72.08-.7.08-.7 1.16.08 1.77 1.19 1.77 1.19 1.03 1.77 2.7 1.26 3.36.96.1-.75.4-1.26.73-1.55-2.56-.29-5.25-1.28-5.25-5.7 0-1.26.45-2.29 1.19-3.1-.12-.29-.52-1.46.11-3.05 0 0 .97-.31 3.18 1.18a11.06 11.06 0 0 1 5.79 0c2.21-1.49 3.18-1.18 3.18-1.18.63 1.59.23 2.76.11 3.05.74.81 1.19 1.84 1.19 3.1 0 4.43-2.7 5.41-5.27 5.69.41.36.78 1.07.78 2.15 0 1.55-.01 2.8-.01 3.18 0 .31.21.68.8.56A11.51 11.51 0 0 0 23.5 12C23.5 5.65 18.35.5 12 .5Z"/>
        </svg>
      </a>
    </div>
  </main>
  <script>
    const sha = document.getElementById("sha");
    const orig = sha.textContent;
    let timer;
    const copy = async () => {
      try {
        await navigator.clipboard.writeText(orig);
        sha.classList.add("copied");
        sha.title = "Copied SHA-256";
        clearTimeout(timer);
        timer = setTimeout(() => {
          sha.classList.remove("copied");
          sha.title = "Click to copy SHA-256";
        }, 1200);
      } catch {}
    };
    sha.addEventListener("click", () => {
      if (window.getSelection()?.toString()) return;
      copy();
    });
    sha.addEventListener("keydown", (e) => {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); copy(); }
    });
  </script>
</body>
</html>
`;

const PRIVACY_HTML = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Privacy Policy — xsComic</title>
  <meta name="theme-color" content="#ffffff">
  <link rel="icon" type="image/svg+xml" href="/favicon.svg">
  <style>
    *, *::before, *::after { box-sizing: border-box; }
    body {
      margin: 0;
      background: #ffffff;
      color: #092346;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif;
      -webkit-font-smoothing: antialiased;
      line-height: 1.6;
      padding: clamp(32px, 6vw, 72px) 24px;
    }
    main { max-width: 620px; margin: 0 auto; }
    h1 { font-size: 28px; margin: 0 0 8px; letter-spacing: -0.02em; }
    .sub { color: #5c6675; font-size: 14px; margin: 0 0 28px; }
    h2 { font-size: 16px; margin: 24px 0 8px; }
    p { margin: 0 0 14px; color: #243447; font-size: 15px; }
    a { color: #092346; text-underline-offset: 3px; }
    a:hover { color: #e62f27; }
    .back { display: inline-block; margin-top: 24px; font-size: 14px; font-weight: 600; text-decoration: none; }
  </style>
</head>
<body>
  <main>
    <h1>xsComic Privacy Policy</h1>
    <p class="sub">Last updated: December 2026</p>
    <h2>No Data Collection</h2>
    <p>xsComic does not collect, store, transmit, or share any personal data, usage analytics, crash reports, advertising identifiers, or telemetry.</p>
    <h2>Local-Only Processing</h2>
    <p>All comic archives, image folders, cover thumbnails, reading positions, and preferences remain strictly on your device. xsComic makes no network connections.</p>
    <h2>Permissions</h2>
    <p>When you choose to save a shared page to your Photos library on iOS or iPadOS, xsComic requests add-only Photos access solely to write that image.</p>
    <h2>Contact</h2>
    <p>Questions or issues can be reported at <a href="${RELEASE.githubUrl}/issues">${RELEASE.githubUrl}/issues</a>.</p>
    <a class="back" href="/">&larr; Back to xsComic</a>
  </main>
</body>
</html>
`;

const DOWNLOADS: Record<string, { key: string; contentType: string; downloadName: string }> = {
  [`/download/${RELEASE.filename}`]: {
    key: RELEASE.filename,
    contentType: "application/x-apple-diskimage",
    downloadName: RELEASE.filename,
  },
  "/download/latest": {
    key: RELEASE.filename,
    contentType: "application/x-apple-diskimage",
    downloadName: RELEASE.filename,
  },
};

const SECURITY_HEADERS: Record<string, string> = {
  "X-Content-Type-Options": "nosniff",
  "Referrer-Policy": "strict-origin-when-cross-origin",
  "X-Frame-Options": "DENY",
};

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);

    if (url.hostname === "www.xscomic.net") {
      url.hostname = "xscomic.net";
      return Response.redirect(url.toString(), 301);
    }

    if (request.method !== "GET" && request.method !== "HEAD") {
      return new Response("Method Not Allowed", {
        status: 405,
        headers: { Allow: "GET, HEAD" },
      });
    }

    if (url.pathname === "/" || url.pathname === "/index.html") {
      return new Response(request.method === "HEAD" ? null : HTML, {
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Cache-Control": "public, max-age=300",
          ...SECURITY_HEADERS,
        },
      });
    }

    if (url.pathname === "/privacy" || url.pathname === "/privacy/" || url.pathname === "/privacy.html") {
      return new Response(request.method === "HEAD" ? null : PRIVACY_HTML, {
        headers: {
          "Content-Type": "text/html; charset=utf-8",
          "Cache-Control": "public, max-age=300",
          ...SECURITY_HEADERS,
        },
      });
    }

    const asset = DOWNLOADS[url.pathname];
    if (!asset) {
      return new Response("Not Found", { status: 404, headers: SECURITY_HEADERS });
    }

    // Serve R2-backed assets and releases through Cloudflare's edge cache.
    const cache = caches.default;
    const cacheKey = new Request(url.toString(), { method: "GET" });
    if (request.method === "GET") {
      const cached = await cache.match(cacheKey);
      if (cached) return cached;
    }

    const object =
      request.method === "HEAD"
        ? await env.RELEASES.head(asset.key)
        : await env.RELEASES.get(asset.key);

    if (!object) {
      return new Response("Not Found", { status: 404, headers: SECURITY_HEADERS });
    }

    const headers = new Headers(SECURITY_HEADERS);
    object.writeHttpMetadata(headers);
    headers.set("Content-Type", asset.contentType);
    headers.set("ETag", object.httpEtag);
    headers.set("Content-Length", String(object.size));
    headers.set(
      "Cache-Control",
      url.pathname === "/download/latest"
        ? "public, max-age=300"
        : "public, max-age=31536000, immutable",
    );
    if (asset.downloadName) {
      headers.set("Content-Disposition", `attachment; filename="${asset.downloadName}"`);
    }

    if (request.method === "HEAD") {
      return new Response(null, { status: 200, headers });
    }

    const body = (object as R2ObjectBody).body;
    const [resBody, cacheBody] = body.tee();
    const response = new Response(resBody, { status: 200, headers });
    ctx.waitUntil(cache.put(cacheKey, new Response(cacheBody, { status: 200, headers })));
    return response;
  },
};
