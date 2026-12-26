import test from "node:test";
import assert from "node:assert/strict";
import {validateAssignments} from "../validate.mjs";

const sample = {
  title: "Reading Quiz",
  course: "AP Psychology",
  deadline: "December 21",
  url: "https://example.schoology.com/assignment/123",
  status: "upcoming"
};

test("Accept valid assignments", () => {
  assert.deepEqual(validateAssignments([sample]), [sample]);
});

test("Reject external URLs", () => {
  assert.throws(() => validateAssignments([
    {...sample, url: "https://example.com"}
  ]));
});

test("Reject invalid status", () => {
  assert.throws(() => validateAssignments([
    {...sample, status: "invalid"}
  ]));
});

test("Reject oversized lists", () => {
  assert.throws(() => validateAssignments(Array(501).fill(sample)));
});

test("Strip unexpected fields", () => {
  const result = validateAssignments([{...sample, extra: "ignored"}]);
  assert.deepEqual(result, [sample]);
});
