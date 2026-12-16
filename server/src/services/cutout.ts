import { spawn } from "node:child_process";
export interface CutoutProvider {
  run(preview: Buffer): Promise<Buffer | null>;
}
export class Imgly implements CutoutProvider {
  constructor(private timeout = 15000) {}
  run(preview: Buffer) {
    return new Promise<Buffer | null>((resolve) => {
      const child = spawn(process.execPath, ["scripts/infer.mjs"], {
        windowsHide: true,
        stdio: ["pipe", "pipe", "ignore"],
        env: {
          SystemRoot: process.env.SystemRoot,
          PATH: process.env.PATH,
          TEMP: process.env.TEMP,
        },
      });
      const parts: Buffer[] = [];
      let failed = false;
      child.stdin.on("error", () => {
        failed = true;
      });
      child.stdin.end(preview);
      const timer = setTimeout(() => {
        failed = true;
        child.kill();
      }, this.timeout);
      child.stdout.on("data", (b) => parts.push(b));
      child.on("error", () => {
        failed = true;
      });
      // Wait for OS process exit, even on timeout, before launching another inference.
      child.on("close", (code) => {
        clearTimeout(timer);
        resolve(
          !failed && code === 0 && parts.length ? Buffer.concat(parts) : null,
        );
      });
    });
  }
}
export class Queue {
  private tail = Promise.resolve();
  constructor(private provider: CutoutProvider) {}
  add(preview: Buffer | (() => Buffer), valid: () => boolean) {
    const result = this.tail
      .then(() =>
        valid()
          ? this.provider.run(
              typeof preview === "function" ? preview() : preview,
            )
          : null,
      )
      .catch(() => null);
    this.tail = result.then(() => {});
    return result;
  }
}
