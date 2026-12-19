// Cloudflare's static assets answer a request for part of a file with the whole file, and Safari won't
// play a video served that way. This runs only for the film (run_worker_first in wrangler.jsonc): it
// takes the file from the assets and cuts the asked-for part itself. Every other address is served
// straight from the assets and never reaches this code.
export default {
  async fetch(request, env) {
    const asset = await env.ASSETS.fetch(new Request(request.url, { method: "GET" }));
    const headers = new Headers(asset.headers);
    headers.set("Accept-Ranges", "bytes");
    const range = request.headers.get("Range");
    const head = request.method === "HEAD";
    if (!asset.ok || !range || (request.method !== "GET" && !head)) {
      return new Response(head ? null : asset.body, { status: asset.status, headers });
    }

    const bytes = await asset.arrayBuffer();
    const size = bytes.byteLength;
    const asked = /^bytes=(\d*)-(\d*)$/.exec(range.trim());
    let start = NaN, end = NaN;
    if (asked && asked[1] !== "") {
      start = Number(asked[1]);
      end = asked[2] === "" ? size - 1 : Math.min(Number(asked[2]), size - 1);
    } else if (asked && asked[2] !== "") {
      // "bytes=-500" is the last 500 bytes.
      start = Math.max(size - Number(asked[2]), 0);
      end = size - 1;
    }
    if (!(start >= 0 && start <= end && start < size)) {
      headers.set("Content-Range", `bytes */${size}`);
      headers.delete("Content-Length");
      return new Response(null, { status: 416, headers });
    }
    headers.set("Content-Range", `bytes ${start}-${end}/${size}`);
    headers.set("Content-Length", String(end - start + 1));
    return new Response(head ? null : bytes.slice(start, end + 1), { status: 206, headers });
  },
};
