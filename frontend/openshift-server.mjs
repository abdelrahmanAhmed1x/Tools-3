import { createReadStream } from "node:fs";
import { createServer, request } from "node:http";
import { extname, resolve, sep } from "node:path";
import { fileURLToPath } from "node:url";

const dist = fileURLToPath(new URL("./dist", import.meta.url));
const mime = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".svg": "image/svg+xml",
  ".woff2": "font/woff2",
};

function proxy(req, res) {
  const upstream = request({
    hostname: "backend",
    port: 8082,
    method: req.method,
    path: req.url,
    headers: req.headers,
    timeout: 35_000,
  }, (reply) => {
    res.writeHead(reply.statusCode, reply.headers);
    reply.pipe(res);
    reply.on("error", () => res.destroy());
  });
  upstream.on("timeout", () => upstream.destroy());
  upstream.on("error", () => {
    if (res.headersSent) res.destroy();
    else res.writeHead(502).end("Backend unavailable");
  });
  res.on("close", () => upstream.destroy());
  req.pipe(upstream);
}

createServer((req, res) => {
  const pathname = req.url.split("?")[0];
  if (pathname.startsWith("/api/") || pathname === "/health") {
    proxy(req, res);
    return;
  }
  if (pathname === "/healthz") {
    res.writeHead(200, { "Content-Type": "text/plain" }).end("ok\n");
    return;
  }
  if (req.method !== "GET" && req.method !== "HEAD") {
    res.writeHead(405, { Allow: "GET, HEAD" }).end();
    return;
  }

  // Vite emits static bundles under /assets. Other paths use React's entry point.
  const assets = resolve(dist, "assets");
  const file = pathname.startsWith("/assets/") ? resolve(dist, "." + pathname) : resolve(dist, "index.html");
  if (file !== resolve(dist, "index.html") && !file.startsWith(assets + sep)) {
    res.writeHead(404).end();
    return;
  }
  const stream = createReadStream(file);
  stream.on("open", () => {
    res.writeHead(200, { "Content-Type": mime[extname(file)] ?? "application/octet-stream" });
    if (req.method === "HEAD") {
      stream.destroy();
      res.end();
    } else {
      stream.pipe(res);
    }
  });
  stream.on("error", () => {
    if (res.headersSent) res.destroy();
    else res.writeHead(404).end();
  });
  res.on("close", () => stream.destroy());
}).listen(8080, "0.0.0.0");
