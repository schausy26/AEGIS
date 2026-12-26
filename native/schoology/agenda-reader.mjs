import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {validateAgenda} from "./agenda.mjs";

const directory = path.join(
  os.homedir(),
  "Library/Application Support/AEGIS/Schoology"
);

export function readAgendas() {
  const entries = [];

  for (const file of fs.readdirSync(directory)) {
    if (!/^agenda-\d+\.json$/.test(file)) continue;

    const target = path.join(directory, file);
    const info = fs.lstatSync(target);

    if (!info.isFile() ||
        info.uid !== process.getuid() ||
        (info.mode & 0o077) !== 0 ||
        info.size > 262144) continue;

    const agenda = validateAgenda(
      JSON.parse(fs.readFileSync(target, "utf8"))
    );

    for (const entry of agenda.entries) {
      entries.push({
        courseID: agenda.courseID,
        scannedAt: agenda.scannedAt,
        ...entry
      });
    }
  }

  return entries;
}
