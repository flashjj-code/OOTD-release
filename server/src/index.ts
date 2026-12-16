import { serve } from "@hono/node-server";
import { hostname } from "node:os";
import { resolve } from "node:path";
import { existsSync, writeFileSync } from "node:fs";
import { create } from "./app.js";
import { day } from "./db/backup.js";
const root = resolve(process.env.OOTD_DATA || "data");
const { app, media, backup, db } = create(root);
let last = "";
function daily() {
  const now = new Date();
  const time = now.toLocaleTimeString("sv-SE", { timeZone: "Asia/Shanghai" });
  const date = day(now);
  if (time < "03:30" || date === last) return;
  if (
    time.slice(0, 5) !== "03:30" &&
    existsSync(resolve(root, "backups", date, "ootd.db"))
  ) {
    last = date;
    return;
  }
  last = date;
  void backup.run().catch(() => {
    last = "";
    console.error("备份失败");
  });
}
function listen(port: number) {
  const server = serve({ fetch: app.fetch, hostname: "0.0.0.0", port }, () => {
    writeFileSync(resolve(root, "port"), String(port));
    console.log(
      "建议固定局域网 IP 或使用主机名 http://" + hostname() + ".local:" + port,
    );
    db.prepare(
      "UPDATE wardrobe_items SET cutout_status='fallback' WHERE cutout_status='pending'",
    ).run();
    media.clean();
    setInterval(media.clean, 6 * 3600000);
    daily();
    setInterval(daily, 60000);
  });
  server.once("error", (e: NodeJS.ErrnoException) => {
    if (!process.env.PORT && port === 3210 && e.code === "EACCES") {
      console.warn("系统保留 3210，尝试 13210");
      listen(13210);
    } else {
      console.error("监听失败", port, e.code);
      process.exitCode = 1;
    }
  });
}
listen(Number(process.env.PORT || 3210));
