import { readFileSync } from "node:fs";
import { resolve } from "node:path";
const port = Number(
  process.env.PORT ||
    readFileSync(resolve(process.env.OOTD_DATA || "data", "port"), "utf8"),
);
const res = await fetch("http://127.0.0.1:" + port + "/api/admin/backup", {
  method: "POST",
  redirect: "error",
});
if (!res.ok) throw Error("备份失败");
console.log(await res.json());
