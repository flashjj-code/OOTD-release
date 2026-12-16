import Database from "better-sqlite3";
import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { schema } from "./schema.js";
export function open(root: string) {
  for (const dir of ["tmp", "originals", "previews", "thumbs", "cutouts"])
    mkdirSync(join(root, "uploads", dir), { recursive: true });
  const db = new Database(join(root, "ootd.db"));
  db.pragma("journal_mode=WAL");
  db.pragma("foreign_keys=ON");
  const version = db.pragma("user_version", { simple: true });
  if (version === 0)
    db.transaction(() => {
      db.exec(schema);
      db.pragma("user_version=1");
    })();
  else if (version !== 1) throw Error("不支持的数据库版本");
  return db;
}
