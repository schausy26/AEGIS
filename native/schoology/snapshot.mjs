import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import {randomUUID} from "node:crypto";
import {validateAssignments} from "./validate.mjs";

const directory = path.join(
  os.homedir(),
  "Library/Application Support/AEGIS/Schoology"
);

export function saveSnapshot(items) {
  const assignments = validateAssignments(items);

  fs.mkdirSync(directory, {
    recursive: true,
    mode: 0o700
  });

  const info = fs.lstatSync(directory);
  if (!info.isDirectory() ||
      info.uid !== process.getuid() ||
      (info.mode & 0o077) !== 0)
    throw Error("Unsafe storage directory");

  const target = path.join(directory, "assignments.json");
  const temp = path.join(directory, randomUUID());

  const data = JSON.stringify({
    version: 1,
    capturedAt: Date.now(),
    assignments
  });

  try {
    fs.writeFileSync(temp, data, {
      mode: 0o600,
      flag: "wx"
    });
    fs.renameSync(temp, target);
  } finally {
    fs.rmSync(temp, {force: true});
  }

  return assignments.length;
}

import {validateAgenda} from "./agenda.mjs";

export function saveAgenda(input) {
  const agenda = validateAgenda(input);

  fs.mkdirSync(directory, {
    recursive: true,
    mode: 0o700
  });

  const info = fs.lstatSync(directory);
  if (!info.isDirectory() ||
      info.uid !== process.getuid() ||
      (info.mode & 0o077) !== 0)
    throw Error("Unsafe storage directory");

  const target = path.join(
    directory, `agenda-${agenda.courseID}.json`
  );

  const temp = path.join(directory, randomUUID());

  try {
    fs.writeFileSync(temp, JSON.stringify(agenda), {
      mode: 0o600,
      flag: "wx"
    });
    fs.renameSync(temp, target);
  } finally {
    fs.rmSync(temp, {force: true});
  }

  return agenda.entries.length;
}
