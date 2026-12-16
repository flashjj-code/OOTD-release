import { pathToFileURL } from "node:url";
import { resolve, sep } from "node:path";
import { readFileSync } from "node:fs";
import net from "node:net";
import dgram from "node:dgram";
// Inference may only load bundled resources.
function offline() {
  throw Error("offline");
}
net.Socket.prototype.connect = offline;
dgram.createSocket = offline;
globalThis.fetch = offline;
try {
  const { removeBackground } = await import("@imgly/background-removal-node");
  const output = await removeBackground(
    new Blob([readFileSync(0)], { type: "image/webp" }),
    { publicPath: pathToFileURL(resolve("models") + sep).href, model: "small" },
  );
  process.stdout.write(Buffer.from(await output.arrayBuffer()));
} catch {
  process.exitCode = 1;
}
