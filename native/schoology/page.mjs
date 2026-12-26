const ORIGIN = "https://example.schoology.com";
const COURSE = "/course/1000000001";
const SECTIONS = new Set([COURSE, COURSE + "/materials", COURSE + "/assignments", COURSE + "/agenda"]);
const DAYS = ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY"];
const TYPES = ["DEADLINE", "CLASS ACTIVITY", "NO SCHOOL", "ASSESSMENT"];

export function allowedCourseURL(value) {
  if (typeof value !== "string" || !value || value.length > 500) return false;
  let url;
  try { url = new URL(value); } catch { return false; }
  if (url.protocol !== "https:" || url.hostname !== "example.schoology.com" ||
      url.port !== "" || url.username !== "" || url.password !== "") return false;
  let path = url.pathname;
  if (path.length > 1 && path.endsWith("/")) path = path.slice(0, -1);
  return SECTIONS.has(path);
}

function text(value, max, multiline = false) {
  if (typeof value !== "string") throw Error("Invalid text");
  const bad = multiline ? /[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f]/ : /[\u0000-\u001f\u007f]/;
  if (bad.test(value)) throw Error("Invalid text");
  const clean = multiline
    ? value.replace(/\r\n?/g, "\n").replace(/\n{3,}/g, "\n\n").trim()
    : value.replace(/\s+/g, " ").trim();
  if (clean.length > max) throw Error("Text too long");
  return clean;
}

function webURL(value, max = 500) {
  if (value === null) return null;
  if (typeof value !== "string" || !value || value.length > max) throw Error("Invalid URL");
  let url;
  try { url = new URL(value); } catch { throw Error("Invalid URL"); }
  if (!["https:", "http:"].includes(url.protocol) || url.username !== "" || url.password !== "") {
    throw Error("Invalid URL");
  }
  return url.href;
}

function assignmentURL(value) {
  if (value === null) return null;
  if (typeof value !== "string" ||
      !/^https:\/\/example\.schoology\.com\/assignment\/\d{1,20}\/?$/.test(value)) {
    throw Error("Invalid assignment URL");
  }
  return value;
}

function list(value, max, map) {
  if (!Array.isArray(value) || value.length > max) throw Error("Invalid list");
  return value.map(item => {
    if (!item || typeof item !== "object" || Array.isArray(item)) throw Error("Invalid item");
    return map(item);
  });
}

export function validateCoursePage(page, now = Date.now()) {
  if (!page || typeof page !== "object" || Array.isArray(page)) throw Error("Invalid page");
  if (!allowedCourseURL(page.url)) throw Error("Invalid page URL");
  if (!Number.isSafeInteger(page.scannedAt) || page.scannedAt <= 0 ||
      page.scannedAt > now + 5000) throw Error("Invalid timestamp");

  const result = {
    url: page.url,
    title: text(page.title ?? "", 200),
    course: text(page.course ?? "", 200),
    scannedAt: page.scannedAt,
    assignments: list(page.assignments ?? [], 80, item => {
      const title = text(item.title, 300);
      if (!title) throw Error("Invalid assignment");
      return {
        title,
        deadline: text(item.deadline ?? "", 200),
        url: assignmentURL(item.url ?? null)
      };
    }),
    deadlines: list(page.deadlines ?? [], 80, item => {
      const value = text(item.text, 300);
      if (!value) throw Error("Invalid deadline");
      return {
        text: value,
        title: text(item.title ?? "", 200),
        url: webURL(item.url ?? null)
      };
    }),
    folders: list(page.folders ?? [], 80, item => {
      const name = text(item.name, 200);
      if (!name) throw Error("Invalid folder");
      const url = webURL(item.url ?? null);
      if (url !== null && !url.startsWith(ORIGIN + "/")) throw Error("Invalid folder URL");
      return {name, url};
    }),
    agenda: list(page.agenda ?? [], 120, item => {
      const day = text(item.day, 12).toUpperCase();
      if (!DAYS.includes(day)) throw Error("Invalid day");
      if (!TYPES.includes(item.type)) throw Error("Invalid classification");
      const description = text(item.description, 500);
      if (!description) throw Error("Invalid agenda entry");
      return {day, type: item.type, description};
    }),
    sources: list(page.sources ?? [], 80, item => {
      const label = text(item.text, 300);
      if (!label) throw Error("Invalid link");
      return {text: label, url: webURL(item.url)};
    }),
    text: text(page.text, 2400, true)
  };
  if (!result.text) throw Error("Empty page");
  return result;
}

export function allowedBridgeError(value) {
  return ["not_open", "wrong_page", "tab_closed", "timeout", "empty", "unavailable"].includes(value);
}
