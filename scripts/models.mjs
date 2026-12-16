import { readFileSync, writeFileSync, mkdirSync, copyFileSync } from "node:fs";
const dir = "node_modules/@imgly/background-removal-node/dist/";
const key = "/models/small",
  model = JSON.parse(readFileSync(dir + "resources.json", "utf8"))[key];
mkdirSync("models", { recursive: true });
for (const file of ["LICENSE.md", "ThirdPartyLicenses.json"])
  copyFileSync(dir + "../" + file, "models/" + file);
for (const part of model.chunks)
  copyFileSync(dir + part.hash, "models/" + part.hash);
writeFileSync(
  "models/resources.json",
  JSON.stringify({ [key]: model }, null, 2),
);
