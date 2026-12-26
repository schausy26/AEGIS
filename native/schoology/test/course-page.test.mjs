import test from "node:test";
import assert from "node:assert/strict";
import vm from "node:vm";
import {readFileSync} from "node:fs";
import {validateCoursePage} from "../page.mjs";

const code = readFileSync(new URL("../chrome/reader.js", import.meta.url), "utf8");

function element({text = "", href = null, visible = true, row = null} = {}) {
  return {
    getClientRects: () => (visible ? [{}] : []),
    getAttribute: key => (key === "href" ? href : null),
    innerText: text,
    textContent: text,
    closest: () => row,
    parentElement: row,
    querySelector: () => null
  };
}

function pageDocument({ready = "complete", content = null, title = "World History"} = {}) {
  return {
    readyState: ready,
    title,
    body: content,
    documentElement: content,
    querySelector: () => content,
    createTreeWalker: () => {
      const nodes = [
        {nodeValue: "Course overview"},
        {nodeValue: "Weekly agenda"}
      ];
      let index = -1;
      return {
        get currentNode() { return {nodeValue: nodes[index].nodeValue,
          parentElement: {getClientRects: () => [{}], closest: () => null}}; },
        nextNode: () => { index++; return index < nodes.length; }
      };
    }
  };
}

function run(options, pathname = "/course/1000000001/materials") {
  const context = {
    location: {origin: "https://example.schoology.com", pathname, search: "?folder=7"},
    document: pageDocument(options),
    URL, Date, NodeFilter: {SHOW_TEXT: 4}
  };
  return JSON.parse(JSON.stringify(vm.runInNewContext(code + "\nreadCoursePage()", context)));
}

test("course page extraction detects assignments, deadlines, folders, agenda and sources", () => {
  const row = {innerText: "Essay Due Friday | World History"};
  const assignment = element({text: "Essay", href: "/assignment/123", row});
  const hidden = element({text: "Hidden", href: "/assignment/999", visible: false});
  const folder = element({
    text: "Unit 4 Sources",
    href: "https://example.schoology.com/course/1000000001/materials?folder=7"
  });
  const external = element({text: "Source packet", href: "https://example.org/source.pdf"});
  const reading = element({text: "Reading", href: "/file/456"});
  const deadline = {
    getClientRects: () => [{}],
    closest: () => null,
    innerText: "Due Monday",
    querySelector: () => ({getAttribute: () => "/assignment/123", innerText: "Essay"})
  };
  const anchors = [assignment, hidden, folder, external, reading];
  const table = {
    rows: [
      {cells: [{innerText: "Monday"}, {innerText: "Tuesday"}]},
      {cells: [{innerText: "Essay due"}, {innerText: "Unit 4 quiz"}]}
    ],
    querySelector: () => null
  };
  const content = {
    querySelectorAll: selector => selector === "a[href]" ? anchors
      : selector === "table" ? [table]
      : anchors.concat([deadline]),
    innerText: "Course overview"
  };
  const result = run({content});
  assert.equal(result.error, undefined);
  assert.equal(result.course, "World History");
  assert.deepEqual(result.assignments,
    [{title: "Essay", deadline: "Friday", url: "https://example.schoology.com/assignment/123"}]);
  assert.deepEqual(result.folders, [{
    name: "Unit 4 Sources",
    url: "https://example.schoology.com/course/1000000001/materials?folder=7"
  }]);
  assert.deepEqual(result.agenda, [
    {day: "MONDAY", type: "DEADLINE", description: "Essay due"},
    {day: "TUESDAY", type: "ASSESSMENT", description: "Unit 4 quiz"}
  ]);
  assert.ok(result.sources.some(item => item.text === "Source packet" &&
    item.url === "https://example.org/source.pdf"));
  assert.ok(result.sources.some(item => item.text === "Reading" &&
    item.url === "https://example.schoology.com/file/456"));
  assert.ok(result.sources.some(item => item.text === "Essay"));
  assert.ok(result.deadlines.some(item => item.text === "Due Monday" &&
    item.title === "Essay" && item.url === "https://example.schoology.com/assignment/123"));
  assert.match(result.text, /Course overview/);
  assert.ok(!result.assignments.some(item => item.title === "Hidden"));
  const validated = validateCoursePage(result, Date.now());
  assert.equal(validated.assignments.length, 1);
});

test("course page extraction waits for loading and rejects other Schoology pages", () => {
  assert.deepEqual(run({ready: "loading", content: null}), {error: "loading"});
  assert.deepEqual(run({content: null}, "/course/1000000001/materials/other"),
    {error: "wrong_page"});
  assert.deepEqual(run({content: {querySelectorAll: () => [], innerText: ""}}, "/home"),
    {error: "wrong_page"});
});
