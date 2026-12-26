import {statusQuery} from "./statuses.mjs";
import {prioritize} from "./priority.mjs";
import {filterCourse} from "./courses.mjs";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {validateAssignments} from "./validate.mjs";

import {readAgendas} from "./agenda-reader.mjs";

const query = process.argv.slice(2).join(" ").toLowerCase();
if (!statusQuery(query, filterCourse)) runDashboardQuery();

function runDashboardQuery() {
  const file = path.join(os.homedir(),
    "Library/Application Support/AEGIS/Schoology/assignments.json");

  const data = JSON.parse(fs.readFileSync(file, "utf8"));
  const items = validateAssignments(data.assignments);

  const exportAge = Date.now() - data.capturedAt;

  if (!Number.isFinite(exportAge) || exportAge < 0 ||
      exportAge > 20 * 60 * 1000) {
    console.log("WARNING — Dashboard export may be outdated.");
    console.log("Refresh Schoology Home and sync again.");
  }

  function day(offset) {
    const date = new Date();
    date.setDate(date.getDate() + offset);
    return date.toLocaleDateString("en-US", {
      month: "long",
      day: "numeric",
      year: "numeric"
    });
  }

  let results = items;

  if (query.includes("tomorrow"))
    results = items.filter(a => a.deadline.includes(day(1)));
  else if (query.includes("today"))
    results = items.filter(a => a.deadline.includes(day(0)));
  else if (query.includes("overdue"))
    results = items.filter(a => a.status === "overdue");

  results = filterCourse(results, query);
  results = prioritize(results);
  console.log("AEGIS — Schoology");
  console.log("Last export:", new Date(data.capturedAt).toLocaleString());

  for (const a of results) {
    console.log(`\n[${a.priority}] ${a.title}\n${a.course}\n${a.deadline}`);
  }

  console.log(`\n${results.length} assignments found.`);

  const courseNames = {
    "1000000001": "WORLD HISTORY B"
  };

  const agendaItems = readAgendas()
    .filter(e => e.type === "DEADLINE")
    .map(e => ({
      ...e,
      course: courseNames[e.courseID] || `Course ${e.courseID}`
    }));

  let matching = filterCourse(agendaItems, query);

  if (query.includes("today") || query.includes("tomorrow")) {
    const target = new Date();
    if (query.includes("tomorrow"))
      target.setDate(target.getDate() + 1);

    const weekday = target.toLocaleDateString("en-US", {
      weekday: "long"
    }).toUpperCase();

    matching = matching.filter(e => e.day === weekday);
  }

  if (matching.length && !query.includes("overdue")) {
    console.log("\nADDITIONAL COURSE DEADLINES");
    console.log("Calendar dates require confirmation.");

    for (const entry of matching) {
      console.log(
        `\n${entry.course}\n${entry.day}\n${entry.description}`
      );
    }
  }
}
