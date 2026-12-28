// The static host returned entire recordings for range probes. Serve the
// browser's requested slice of these few small, fixed recordings instead.
async function recording(request, assets) {
  if (!["GET", "HEAD"].includes(request.method))
    return new Response(null, { status: 405, headers: { Allow: "GET, HEAD" } });
  const source = await assets.fetch(new URL(new URL(request.url).pathname, request.url).href);
  if (source.status !== 200) return source;
  const headers = new Headers(source.headers);
  headers.set("Accept-Ranges", "bytes");
  if (request.method === "HEAD") return new Response(null, { headers });
  const range = /^bytes=(\d*)-(\d*)$/i.exec(request.headers.get("Range") ?? "");
  const validator = request.headers.get("If-Range");
  if (!range || !(range[1] || range[2]) || (validator && validator !== headers.get("ETag")))
    return new Response(source.body, { headers });

  const bytes = await source.arrayBuffer();
  const size = bytes.byteLength;
  const start = range[1] ? Number(range[1]) : Math.max(0, size - Number(range[2]));
  const end = range[1] && range[2] ? Math.min(Number(range[2]), size - 1) : size - 1;
  if (start > end)
    return new Response(null, { status: 416, headers: { "Content-Range": "bytes */" + size } });
  headers.set("Content-Range", `bytes ${start}-${end}/${size}`);
  headers.set("Content-Length", String(end - start + 1));
  return new Response(bytes.slice(start, end + 1), { status: 206, headers });
}

const actions = new Set([
  "view",
  "play",
  "seek",
  "speed",
  "docs",
  "install",
  "github",
]);
const ignore = () => new Response(null, { status: 204 });

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (/^\/(voices\/)?[a-z]+\.m4a$/.test(url.pathname)) return recording(request, env.ASSETS);
    const action = /^\/_events\/([a-z]+)$/.exec(url.pathname)?.[1];
    if (!actions.has(action) || url.search)
      return new Response(null, { status: 404 });
    if (request.method !== "POST")
      return new Response(null, { status: 405, headers: { Allow: "POST" } });

    const h = request.headers;
    if (
      url.origin !== "https://spokn.nheer.io" ||
      h.get("Origin") !== url.origin ||
      h.get("Sec-Fetch-Site") !== "same-origin" ||
      h.get("X-Site-Event") !== "1" ||
      h.get("DNT") === "1" ||
      h.get("Sec-GPC") === "1" ||
      /bot|crawler|spider|headless/i.test(h.get("User-Agent") ?? "") ||
      (request.body && h.get("Content-Length") !== "0")
    )
      return ignore();

    try {
      // workerd can give an empty POST a zero-length stream.
      if (request.body && (await request.arrayBuffer()).byteLength)
        return ignore();
      const { success } = await env.EVENT_LIMIT.limit({ key: action });
      if (!success || (await env.COUNTERS.record(action))) return ignore();
    } catch {
      // Never pass a binding failure on to the browser.
    }
    return new Response(null, { status: 503 });
  },
};
