const status = document.getElementById("status");
const results = document.getElementById("results");

function display(items) {
  results.replaceChildren();

  for (const item of items) {
    const card = document.createElement("div");
    card.style.cssText =
      "padding:12px;margin-top:10px;background:#1e293b;border-radius:10px";

    const title = document.createElement(item.url ? "a" : "strong");
    title.textContent = item.title;
    if (item.url) title.href = item.url;
    title.target = "_blank";
    title.rel = "noopener noreferrer";
    title.style.color = "#93c5fd";

    const course = document.createElement("div");
    course.textContent = item.course;
    course.style.color = "#94a3b8";

    const due = document.createElement("div");
    due.textContent = item.deadline;
    due.style.color = item.status === "overdue"
      ? "#f87171" : "#4ade80";

    card.append(title, course, due);
    results.appendChild(card);
  }
}

document.getElementById("sync").onclick = async () => {
  status.textContent = "Syncing...";
  try {
    const [tab] = await chrome.tabs.query({
      active: true,
      currentWindow: true
    });

    const [response] = await chrome.scripting.executeScript({
      target: {tabId: tab.id},
      func: readSchoology
    });

    const items = response.result;

    if (!items?.length) {
      status.textContent = "No assignments detected.";
      return;
    }

    await chrome.storage.local.set({
      assignments: items,
      lastSync: Date.now()
    });

    const overdue = items.filter(
      i => i.status === "overdue"
    ).length;

    status.textContent =
      `${items.length - overdue} upcoming | ${overdue} overdue`;

    display(items);
  } catch {
    status.textContent = "Open Schoology Home first.";
  }
};

chrome.storage.local.get(
  ["assignments", "lastSync"]
).then(({assignments, lastSync}) => {
  if (!assignments?.length) return;

  display(assignments);

  const overdue = assignments.filter(
    item => item.status === "overdue"
  ).length;

  status.textContent =
    `${assignments.length - overdue} upcoming | ${overdue} overdue | Last sync: ${new Date(lastSync).toLocaleString()}`;
});

const toggle = document.createElement("button");
toggle.style.marginTop = "10px";

document.getElementById("sync").after(toggle);

async function updateToggle() {
  const {enabled} = await chrome.storage.local.get("enabled");
  toggle.textContent = enabled
    ? "Auto Sync: ON"
    : "Auto Sync: OFF";
  toggle.style.background = enabled
    ? "#15803d"
    : "#475569";
}

toggle.onclick = async () => {
  const {enabled} = await chrome.storage.local.get("enabled");
  await chrome.storage.local.set({enabled: !enabled});
  await updateToggle();
};

updateToggle();

const exportButton = document.createElement("button");
exportButton.textContent = "Send to AEGIS";
exportButton.style.marginTop = "10px";
exportButton.style.background = "#7c3aed";
toggle.after(exportButton);

exportButton.onclick = async () => {
  try {
    const {assignments} = await chrome.storage.local.get("assignments");

    if (!assignments?.length) {
      status.textContent = "Sync assignments first.";
      return;
    }

    const response = await chrome.runtime.sendNativeMessage(
      "com.aegis.schoology",
      {assignments}
    );

    status.textContent = response?.ok
      ? `Success — ${response.count} assignments sent`
      : "Bridge rejected data.";
  } catch (error) {
    status.textContent = error.message;
  }
};

const courseButton = document.createElement("button");
courseButton.textContent = "Scan Course Agenda";
courseButton.style.marginTop = "10px";
courseButton.style.background = "#0369a1";
exportButton.after(courseButton);

courseButton.onclick = async () => {
  try {
    const [tab] = await chrome.tabs.query({
      active: true,
      currentWindow: true
    });

    const [response] = await chrome.scripting.executeScript({
      target: {tabId: tab.id},
      func: () => {
        const course = /^\/course\/(\d+)\/materials\/?$/.exec(location.pathname);
        if (!course || location.origin !== "https://example.schoology.com") return null;

        const tables = [...document.querySelectorAll("table")]
          .filter(t => /monday|tuesday/i.test(t.innerText))
          .filter(t => !t.querySelector("table"))
          .map(t => [...t.rows].map(row =>
            [...row.cells].map(cell => cell.innerText.trim())
          ));
        return {courseID: course[1], tables};
      }
    });

    results.replaceChildren();
    if (!response.result) {
      status.textContent = "Open a Schoology course Materials page.";
      return;
    }
    const {courseID, tables} = response.result;
    const entries = interpretAgenda(tables);
    if (!entries.length) {
      status.textContent = "No agenda found. Saved agendas unchanged.";
      return;
    }
    await chrome.storage.local.set({
      [`agenda_${courseID}`]: {courseID, scannedAt: Date.now(), entries}
    });
    status.textContent = `${entries.length} agenda ${entries.length === 1 ? "entry" : "entries"} saved`;


    try {
      const response = await chrome.runtime.sendNativeMessage(
        "com.aegis.schoology",
        {
          type: "agenda",
          agenda: {
            courseID,
            scannedAt: Date.now(),
            entries
          }
        }
      );

      status.textContent = response?.ok
        ? response.count + " agenda entries sent to AEGIS"
        : "Agenda saved locally; export rejected";
    } catch (error) {
      status.textContent = error.message;
    }

    const output = document.createElement("pre");
    output.style.whiteSpace = "pre-wrap";
    output.textContent = JSON.stringify(entries, null, 2);
    results.appendChild(output);
  } catch {
    status.textContent = "Unable to scan or save the course agenda.";
  }
};

function interpretAgenda(tables) {
  const entries = [];

  for (const [days, ...rows] of tables) {
    if (!days) continue;

    for (const row of rows) {
      row.forEach((text, i) => {
        if (!text || !days[i]) return;

        let type = "CLASS ACTIVITY";

        if (/\bno school\b/i.test(text))
          type = "NO SCHOOL";
        else if (/\b(due|deadline|submit by)\b/i.test(text))
          type = "DEADLINE";
        else if (/\b(quiz|test|exam)\b/i.test(text))
          type = "ASSESSMENT";

        entries.push({
          day: days[i],
          type,
          description: text.replace(/\s+/g, " ").trim()
        });
      });
    }
  }

  return entries;
}

const checkButton = document.createElement("button");
checkButton.textContent = "Check dashboard now";
checkButton.style.marginTop = "10px";
const checkInfo = document.createElement("p");
checkInfo.setAttribute("aria-live", "polite");
toggle.after(checkButton, checkInfo);

async function showCheck() {
  const {backgroundCheck, exportStatus, lastExport} =
    await chrome.storage.local.get(["backgroundCheck", "exportStatus", "lastExport"]);
  const lines = [];
  if (backgroundCheck)
    lines.push(new Date(backgroundCheck.at).toLocaleTimeString() + " · " + backgroundCheck.message);
  if (exportStatus === "failed") lines.push("Last automatic Mac export failed.");
  else if (lastExport) lines.push("Last automatic Mac export " + new Date(lastExport).toLocaleString());
  checkInfo.textContent = lines.join(" — ");
}

checkButton.onclick = async () => {
  checkButton.disabled = true;
  checkInfo.textContent = "Checking Schoology…";
  try {
    await chrome.runtime.sendMessage("checkDashboard");
    await showCheck();
  } catch {
    checkInfo.textContent = "Check failed. Reopen the reader.";
  } finally {
    checkButton.disabled = false;
  }
};
chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== "local") return;
  if (changes.backgroundCheck || changes.lastExport || changes.exportStatus) showCheck();
  if (changes.enabled) updateToggle();
  if (changes.assignments && changes.lastSync) {
    display(changes.assignments.newValue);
    status.textContent = "Last sync " + new Date(changes.lastSync.newValue).toLocaleString();
  }
});
showCheck();

const scanStatus = document.createElement("button");
scanStatus.textContent = "Scan Missing or Recent";
scanStatus.style.marginTop = "10px";
courseButton.after(scanStatus);
scanStatus.onclick = async () => {
  const hint = "Open Schoology Assignments and select Missing or Recent.";
  results.replaceChildren();
  try {
    const [tab] = await chrome.tabs.query({active:true, currentWindow:true});
    const [{result}] = await chrome.scripting.executeScript({
      target: {tabId: tab.id}, func: readAssignmentStatuses
    });
    if (!result) { status.textContent = hint; return; }
    const {filter, items} = result;
    if (!items.length) { status.textContent = "No readable rows. Check the selected filter."; return; }
    const count = items.filter(item => item.status === "Missing").length;
    const scores = items.filter(item => item.grade && item.grade !== "Not Graded").length;
    const finished = items.filter(item => item.recentlyCompleted || item.status === "Completed").length;
    status.textContent = filter === "Recent"
      ? "Recent · " + items.length + " rows · " + scores + " scores posted" +
        (result.hasCompletionList ? " · " + finished + " completed" : "")
      : "Missing · " + items.length + " rows · " + count + " marked Missing";
    const saved = document.createElement("p");
    saved.textContent = "Saving status labels to Mac…";
    results.appendChild(saved);
    const scan = {
      filter, hasCompletionList: result.hasCompletionList,
      items: items.map(({grade, ...item}) => ({
        ...item, grading: grade === null || grade === "Not Graded" ? grade : "Graded"
      }))
    };
    chrome.runtime.sendNativeMessage("com.aegis.schoology", {type:"statuses", scan})
      .then(reply => {
        saved.textContent = reply?.ok && reply.count === items.length
          ? "Status labels saved to Mac" : "Mac did not save this scan.";
      }).catch(() => { saved.textContent = "Mac bridge unavailable. Scan shown here only."; });
    if (!result.hasCompletionList) {
      const note = document.createElement("p");
      note.textContent = "Expand Recently Completed on Schoology and rescan to check completion.";
      results.appendChild(note);
    }
    for (const item of items) {
      const line = document.createElement("p");
      const badge = document.createElement("strong");
      const facts = [];
      if (item.recentlyCompleted) {
        facts.push("Recently Completed");
        if (item.status === "Missing") facts.push("Conflicting Missing badge");
        else if (item.status === "Overdue only") facts.push("Also listed overdue");
        else if (!["Completed", "Unconfirmed"].includes(item.status)) facts.push(item.status);
      } else {
        facts.push(item.status === "Unconfirmed" ? "Submission unconfirmed" : item.status);
      }
      if (item.grade) facts.push(item.grade === "Not Graded" ? item.grade : "Score " + item.grade);
      badge.textContent = facts.join(" · ");
      badge.style.color = item.status === "Missing" ? "#fca5a5" : "#bfdbfe";
      line.append(badge, " — " + item.title + " · " + item.course);
      results.appendChild(line);
    }
  } catch { status.textContent = hint; }
};
