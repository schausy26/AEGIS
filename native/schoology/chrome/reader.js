function readSchoology() {
  if (location.origin !== "https://example.schoology.com" ||
      location.pathname !== "/home") return null;

  const assignments = [];

  function scan(selector, status) {
    const list = document.querySelector(selector);
    if (!list) return;

    for (const row of list.querySelectorAll(".upcoming-event")) {
      if (!row.getClientRects().length) continue;

      const link = row.querySelector(".event-title > a");
      const label = link || row.querySelector(".readonly-title.event-title");
      if (!label?.innerText.trim()) continue;
      if (link && link.origin !== location.origin) continue;
      if (link && !/^\/assignment\/\d+\/?$/.test(link.pathname)) continue;

      const fields = [...row.querySelectorAll(
        ".event-subtitle"
      )].map(el => el.innerText.trim()).filter(Boolean);

      assignments.push({
        title: label.innerText.trim(),
        course: fields[1] || "Unknown",
        deadline: fields[0] || "",
        url: link ? link.origin + link.pathname : null,
        status
      });
    }
  }

  scan("#todo .upcoming-submissions .upcoming-list", "upcoming");
  scan("#todo #overdue-submissions .upcoming-list", "overdue");

  return assignments;
}

function isWorldHistoryURL(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== "https:" || url.hostname !== "example.schoology.com" ||
        url.port !== "" || url.username !== "" || url.password !== "") return false;
    const base = "/course/1000000001";
    let path = url.pathname;
    if (path.length > 1 && path.endsWith("/")) path = path.slice(0, -1);
    return path === base || ["/materials", "/assignments", "/agenda"]
      .some(section => path === base + section);
  } catch { return false; }
}

// Structured read-only extraction from the open World History course page.
// This function is serialized into the tab, so it must stay self-contained.
function readCoursePage() {
  const origin = "https://example.schoology.com";
  const course = "World History";
  const base = "/course/1000000001";
  if (location.origin !== origin) return {error: "wrong_page"};
  let path = location.pathname;
  if (path.length > 1 && path.endsWith("/")) path = path.slice(0, -1);
  if (path !== base && !["/materials", "/assignments", "/agenda"]
      .some(section => path === base + section)) return {error: "wrong_page"};
  if (document.readyState === "loading") return {error: "loading"};

  const clean = (value, max) => String(value || "").replace(/\s+/g, " ").trim().slice(0, max);
  const visible = el => !!(el && el.getClientRects && el.getClientRects().length);
  const safe = (raw, baseURL) => {
    if (!raw || typeof raw !== "string") return null;
    try {
      const url = new URL(raw, baseURL || location.origin);
      if (!["https:", "http:"].includes(url.protocol) || url.username || url.password) return null;
      return url.href.length <= 500 ? url.href : null;
    } catch { return null; }
  };
  const content = document.querySelector("main, [role=main], #main-content, #content, .course-materials") ||
    document.body || document.documentElement;
  if (!content) return {error: "empty"};

  const anchors = [...content.querySelectorAll("a[href]")].filter(visible);
  const assignments = [];
  const folders = [];
  const sources = [];
  const seenAssignments = new Set(), seenFolders = new Set(), seenSources = new Set();

  for (const link of anchors) {
    if (assignments.length >= 80 && folders.length >= 80 && sources.length >= 80) break;
    const url = safe(link.getAttribute("href"));
    if (!url) continue;
    const label = clean(link.innerText || link.textContent || link.getAttribute("aria-label"), 300);
    if (!label) continue;
    let parsed;
    try { parsed = new URL(url); } catch { continue; }

    const assignment = parsed.origin === origin && /^\/assignment\/\d{1,20}\/?$/.test(parsed.pathname);
    if (assignment && assignments.length < 80 && !seenAssignments.has(url)) {
      seenAssignments.add(url);
      const row = link.closest("tr, li, .upcoming-event, .assignment, [role=listitem], article, section") || link.parentElement;
      const rowText = clean(row?.innerText || "", 600);
      const due = rowText.match(/(?:due|deadline|submit by)\s*:?\s*([^|\n]{1,120})/i);
      assignments.push({title: label, deadline: due ? clean(due[1], 200) : "", url});
    }

    const folder = parsed.origin === origin && (
      (parsed.pathname.startsWith(base + "/materials") && (parsed.search || parsed.hash)) ||
      parsed.pathname.startsWith("/folder/") ||
      parsed.pathname.startsWith("/materials/")
    );
    if (folder && folders.length < 80 && !seenFolders.has(url)) {
      seenFolders.add(url);
      folders.push({name: label, url});
    }

    const navigation = parsed.origin === origin && ["/", "/home", "/home/assignments", "/login",
      base, base + "/materials", base + "/assignments", base + "/agenda", "/courses"].includes(
      parsed.pathname.replace(/\/+$/, "") || "/");
    const external = parsed.origin !== origin;
    if ((external || assignment || folder || parsed.pathname.startsWith("/file/") ||
        parsed.pathname.startsWith("/page/")) && !navigation && sources.length < 80 && !seenSources.has(url)) {
      seenSources.add(url);
      sources.push({text: label, url});
    }
  }

  const deadlines = [];
  const seenDeadlines = new Set();
  for (const el of [...content.querySelectorAll("*")].filter(visible)) {
    if (deadlines.length >= 80) break;
    if (el.closest("a, button, input, textarea, select, form, nav")) continue;
    const own = clean(el.innerText || el.textContent, 300);
    if (!own || own.length > 300 || !/\b(due|deadline|submit by|overdue)\b/i.test(own)) continue;
    if (seenDeadlines.has(own)) continue;
    const link = el.querySelector && el.querySelector("a[href]");
    const url = link ? safe(link.getAttribute("href")) : null;
    seenDeadlines.add(own);
    deadlines.push({text: own, title: link ? clean(link.innerText || link.textContent, 200) : "", url});
  }

  const agenda = [];
  const seenAgenda = new Set();
  const tables = content.querySelectorAll ? [...content.querySelectorAll("table")] : [];
  for (const table of tables) {
    if (agenda.length >= 120) break;
    if (table.querySelector("table")) continue;
    const rows = [...(table.rows || [])].map(row => [...(row.cells || [])].map(cell => clean(cell.innerText || cell.textContent, 500)));
    if (rows.length < 2) continue;
    const days = rows[0].map(value => value.toUpperCase());
    const weekday = days.map(value => (value.match(/\b(MONDAY|TUESDAY|WEDNESDAY|THURSDAY|FRIDAY|SATURDAY|SUNDAY)\b/) || [])[1]);
    if (weekday.filter(Boolean).length < 2) continue;
    for (const row of rows.slice(1)) {
      row.forEach((value, index) => {
        if (!value || !weekday[index] || agenda.length >= 120) return;
        let type = "CLASS ACTIVITY";
        if (/\bno school\b/i.test(value)) type = "NO SCHOOL";
        else if (/\b(due|deadline|submit by)\b/i.test(value)) type = "DEADLINE";
        else if (/\b(quiz|test|exam)\b/i.test(value)) type = "ASSESSMENT";
        const key = weekday[index] + "|" + type + "|" + value;
        if (seenAgenda.has(key)) return;
        seenAgenda.add(key);
        agenda.push({day: weekday[index], type, description: value.slice(0, 500)});
      });
    }
  }

  let text = "";
  const walker = document.createTreeWalker ? document.createTreeWalker(content, NodeFilter.SHOW_TEXT) : null;
  if (walker) {
    const lines = [];
    let total = 0;
    while (walker.nextNode() && total < 2400 && lines.length < 80) {
      const node = walker.currentNode;
      const parent = node.parentElement;
      if (!parent || !visible(parent) || parent.closest("script, style, noscript, nav, form")) continue;
      const line = clean(node.nodeValue, 400);
      if (!line || lines[lines.length - 1] === line) continue;
      const clipped = line.slice(0, 2400 - total);
      lines.push(clipped);
      total += clipped.length + 1;
    }
    text = lines.join("\n");
  } else {
    text = clean(content.innerText || content.textContent, 2400);
  }
  if (!text) return {error: "empty"};

  return {
    url: location.origin + location.pathname + (location.search || ""),
    title: clean(document.title, 200),
    course,
    scannedAt: Date.now(),
    assignments: assignments.slice(0, 80),
    deadlines: deadlines.slice(0, 80),
    folders: folders.slice(0, 80),
    agenda: agenda.slice(0, 120),
    sources: sources.slice(0, 80),
    text
  };
}

// Only interpret visible labels. A row in the Missing filter can lack a badge.
function readAssignmentStatuses() {
  if (location.origin !== "https://example.schoology.com" ||
      location.pathname !== "/home/assignments") return null;
  const filter = document.querySelector("input[type=radio]:checked")?.getAttribute("aria-label");
  if (!["Missing", "Recent"].includes(filter)) return null;
  const items = [];
  for (const row of document.querySelectorAll('[aria-label="Assignment list"] [role="link"]')) {
    if (!row.getClientRects().length) continue;
    const lines = row.innerText.split("\n").map(line => line.trim()).filter(Boolean);
    const divider = lines.indexOf("|");
    if (divider < 2) continue;
    const labels = lines.slice(1, divider - 1);
    const status = ["Missing", "Submitted", "Completed", "Late", "Excused"]
      .find(label => labels.includes(label)) ||
      (lines.slice(divider + 1).includes("Overdue") ? "Overdue only" : "Unconfirmed");
    const field = row.querySelector('[aria-label^="Grade is "]');
    const label = field?.getAttribute("aria-label").slice(9).trim();
    const grade = label && /^(?:Not Graded|\d+(?:\.\d+)?%?)$/.test(label) ? label : null;
    items.push({title:lines[0], course:lines[divider - 1], status, grade});
  }
  // Match only unique course/title pairs on both sides. Scores alone say
  // nothing about completion, and the sidebar is collapsed by default.
  const key = (course, title) => JSON.stringify([course, title].map(value =>
    value.trim().replace(/\s+/g, " ").toLowerCase()));
  const completed = new Map();
  for (const event of document.querySelectorAll(".recently-completed-list .recently-completed-event")) {
    if (!event.getClientRects().length) continue;
    const tip = event.querySelector(".infotip");
    const course = (tip?.getAttribute("aria-label") || tip?.title || "").split(" : ")[0];
    const title = event.querySelector(".recently-completed-title")?.innerText.trim().split("\n").at(-1);
    if (!course || !title) continue;
    const id = key(course, title);
    const score = event.querySelector(".recently-completed-grade")?.innerText.trim();
    const grade = score && /^(?:Not Graded|\d+(?:\.\d+)?%?)$/.test(score) ? score : null;
    completed.set(id, {course: course.trim().replace(/\s+/g, " "), title, grade,
      count: (completed.get(id)?.count || 0) + 1});
  }
  const ids = items.map(item => key(item.course, item.title));
  items.forEach((item, index) => {
    const id = ids[index];
    item.recentlyCompleted = completed.get(id)?.count === 1 && ids.indexOf(id) === ids.lastIndexOf(id);
  });
  // The sidebar spans courses even when the main list has a course filter.
  const picker = document.querySelector("#input-field-course-picker-mfe-assignments");
  const allCourses = (picker?.value || picker?.innerText || "").trim() === "All Courses";
  if (filter === "Recent" && allCourses) {
    for (const [id, {count, course, title, grade}] of completed) {
      if (count !== 1 || ids.includes(id)) continue;
      items.push({course, title, grade, status: "Completed", recentlyCompleted: true});
    }
  }
  return {filter, items, hasCompletionList: completed.size > 0};
}
