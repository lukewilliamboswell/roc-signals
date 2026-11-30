import { spawn } from "node:child_process";
import { readFile } from "node:fs/promises";
import { createServer } from "node:http";

const [roc, archive, engineUrl, stagedPlatform, cache, ...args] = process.argv.slice(2);
const artifact = await readFile(archive);
const route = new URL(engineUrl).pathname;
const server = createServer((request, response) => {
  if (request.url === route) {
    response.writeHead(200, { "Content-Length": artifact.length }).end(artifact);
  } else {
    response.writeHead(404).end();
  }
});

function run(args) {
  return new Promise((resolve, reject) => {
    const child = spawn(roc, args, {
      cwd: stagedPlatform,
      env: { ...process.env, XDG_CACHE_HOME: cache },
      stdio: "inherit",
    });
    child.once("error", reject);
    child.once("close", (code) => resolve(code ?? 1));
  });
}

try {
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });
  // Resolve the same archive through loopback to warm Roc's content-addressed
  // package cache. The comparison uses the release URL as the package identity.
  const loopback = `http://127.0.0.1:${server.address().port}${route}`;
  const cached = await run(["deps", "--replace-dep", engineUrl, loopback, "main.roc"]);
  process.exitCode = cached === 0 ? await run(args) : cached;
} finally {
  server.close();
}
