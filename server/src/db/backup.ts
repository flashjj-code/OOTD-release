import Database from "better-sqlite3";
import {
  mkdirSync,
  copyFileSync,
  renameSync,
  rmSync,
  readdirSync,
  existsSync,
} from "node:fs";
import { join, dirname } from "node:path";
export const day = (d = new Date()) =>
  d.toLocaleDateString("sv-SE", { timeZone: "Asia/Shanghai" });
export function backups(db: Database.Database, root: string) {
  const dir = join(root, "backups");
  let active: Promise<string> | undefined;
  const deferred: string[] = [];
  function remove(paths: string[]) {
    for (const file of paths.filter(Boolean)) {
      if (active) deferred.push(file);
      else rmSync(join(root, file), { force: true });
    }
  }
  async function save() {
    const date = day(),
      dest = join(dir, date),
      stage = dest + ".new",
      old = dest + ".old";
    if (existsSync(old) && !existsSync(dest)) renameSync(old, dest);
    rmSync(stage, { recursive: true, force: true });
    mkdirSync(join(stage, "uploads"), { recursive: true });
    const target = join(stage, "ootd.db");
    await db.backup(target);
    const snapshot = new Database(target, { readonly: true });
    try {
      for (const table of ["wardrobe_items", "looks"]) {
        for (const row of snapshot
          .prepare("SELECT * FROM " + table)
          .iterate() as Iterable<Record<string, string>>) {
          for (const [k, v] of Object.entries(row)) {
            if (!k.endsWith("_image_path") || !v) continue;
            if (
              !/^uploads\/(originals|previews|thumbs|cutouts)\/[\w.-]+$/.test(v)
            )
              throw Error("图片路径异常");
            mkdirSync(dirname(join(stage, v)), { recursive: true });
            copyFileSync(join(root, v), join(stage, v));
          }
        }
      }
    } finally {
      snapshot.close();
    }
    rmSync(old, { recursive: true, force: true });
    if (existsSync(dest)) renameSync(dest, old);
    try {
      renameSync(stage, dest);
    } catch (e) {
      if (existsSync(old)) renameSync(old, dest);
      throw e;
    }
    rmSync(old, { recursive: true, force: true });
    for (const name of readdirSync(dir))
      if (
        /^\d{4}-\d\d-\d\d$/.test(name) &&
        Date.parse(date) - Date.parse(name) >= 14 * 86400000
      )
        rmSync(join(dir, name), { recursive: true, force: true });
    return date;
  }
  return {
    remove,
    run: () =>
      (active ??= save().finally(() => {
        active = undefined;
        remove(deferred.splice(0));
      })),
  };
}
