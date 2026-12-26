import test from "node:test";
import assert from "node:assert/strict";
import {allowedCourseURL, validateCoursePage} from "../page.mjs";

const base = "https://example.schoology.com/course/1000000001/materials";
const now = Date.UTC(2026, 11, 22, 16, 0, 0);
const sample = {
  url: base,
  title: "World History",
  course: "World History",
  scannedAt: now,
  assignments: [{title: "Essay", deadline: "Friday", url: "https://example.schoology.com/assignment/123"}],
  deadlines: [{text: "Due Friday", title: "Essay", url: null}],
  folders: [{name: "Unit 4", url: base + "?folder=7"}],
  agenda: [{day: "MONDAY", type: "DEADLINE", description: "Essay due"}],
  sources: [{text: "Source packet", url: "https://example.org/source"}],
  text: "Weekly agenda\nEssay due"
};

test("course URL validation accepts only World History sections", () => {
  for (const url of [
    "https://example.schoology.com/course/1000000001",
    "https://example.schoology.com/course/1000000001/",
    base, base + "/?folder=1", base + "#agenda",
    "https://example.schoology.com/course/1000000001/assignments",
    "https://example.schoology.com/course/1000000001/agenda?week=1"
  ]) assert.ok(allowedCourseURL(url), url);
  for (const url of [
    base + "/other", base + "%2Fother", "http://example.schoology.com/course/1000000001/materials",
    "https://example.schoology.com/course/123/materials",
    "https://example.schoology.com/course/10000000010/materials",
    "https://example.schoology.com.example.com/course/1000000001/materials",
    "https://example.schoology.com:1234/course/1000000001/materials",
    "https://name:pw@example.schoology.com/course/1000000001/materials",
    "https://example.schoology.com/course/1000000001%2Fother",
    "https://example.schoology.com/login", "file:///tmp/test", "", null
  ]) assert.ok(!allowedCourseURL(url), String(url));
});

test("structured page validation normalizes bounded fields", () => {
  const result = validateCoursePage({...sample, extra: "ignored", scannedAt: now - 1000}, now);
  assert.equal(result.url, base);
  assert.deepEqual(result.assignments, sample.assignments);
  assert.deepEqual(result.agenda, sample.agenda);
  assert.equal(result.extra, undefined);
  assert.equal(validateCoursePage(sample, now).sources.length, 1);
});

test("structured page validation rejects bad URLs, links, timestamps and extra bulk", () => {
  const bad = [
    {...sample, url: "https://example.schoology.com/course/123/materials"},
    {...sample, scannedAt: now + 6000},
    {...sample, scannedAt: 0},
    {...sample, assignments: [{title: "Essay", deadline: "", url: "https://example.org/essay"}]},
    {...sample, deadlines: [{text: "Due Friday", title: "", url: "javascript:alert(1)"}]},
    {...sample, folders: [{name: "Unit 4", url: "https://example.org/folder"}]},
    {...sample, agenda: [{day: "FUNDAY", type: "DEADLINE", description: "x"}]},
    {...sample, agenda: [{day: "MONDAY", type: "MADE UP", description: "x"}]},
    {...sample, sources: [{text: "Bad", url: "javascript:alert(1)"}]},
    {...sample, sources: [{text: "Bad", url: "https://user:pw@example.org/"}]},
    {...sample, text: "\u0000"},
    {...sample, text: ""},
    {...sample, text: "a".repeat(2401)},
    {...sample, assignments: Array(81).fill(sample.assignments[0])},
    {...sample, title: "a".repeat(201)}
  ];
  for (const value of bad) assert.throws(() => validateCoursePage(value, now));
  assert.throws(() => validateCoursePage(null, now));
});
